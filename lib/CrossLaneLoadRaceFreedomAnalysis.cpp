// Copyright 2026 The Clspv Authors. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

#include "CrossLaneLoadRaceFreedomAnalysis.h"

#include <cstdint>
#include <optional>

#include "llvm/ADT/APInt.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/GlobalVariable.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Operator.h"

#include "Builtins.h"
#include "BuiltinsEnum.h"
#include "SubgroupUniformityAnalysis.h"
#include "clspv/AddressSpace.h"
#include "clspv/Option.h"
#include "spirv/unified1/spirv.hpp"

using namespace llvm;
using namespace clspv;

namespace {

// Maximum expression recursion depth evaluated by evalConstInt.
constexpr unsigned kMaxConstEvalDepth = 12;

// Maximum pointer-peeling steps in getUnderlyingBaseObj.
constexpr unsigned kMaxBaseObjPeelSteps = 32;

// Maximum number of basic blocks visited in a single CFG race-freedom walk.
constexpr size_t kMaxRaceFreedomCFGBlocks = 64;

// Conservatively evaluates a constant integer expression at each operand's
// exact IR bit width up to kMaxConstEvalDepth levels deep. Returns
// std::nullopt if V depends on non-constant values, uses an unsupported or
// poison-producing operation, or exceeds the recursion depth limit.
std::optional<APInt> evalConstInt(const Value *V, unsigned Depth = 0) {
  if (Depth > kMaxConstEvalDepth) {
    return std::nullopt;
  }
  if (const auto *CI = dyn_cast<ConstantInt>(V)) {
    return CI->getValue();
  }
  if (const auto *BO = dyn_cast<BinaryOperator>(V)) {
    auto L = evalConstInt(BO->getOperand(0), Depth + 1);
    auto R = evalConstInt(BO->getOperand(1), Depth + 1);
    if (!L || !R || L->getBitWidth() != R->getBitWidth()) {
      return std::nullopt;
    }
    unsigned Width = L->getBitWidth();
    switch (BO->getOpcode()) {
    case Instruction::And:
      return *L & *R;
    case Instruction::Or:
      return *L | *R;
    case Instruction::Xor:
      return *L ^ *R;
    case Instruction::Shl:
      if (!R->ult(Width)) {
        return std::nullopt;
      }
      return L->shl(*R);
    case Instruction::LShr:
      if (!R->ult(Width)) {
        return std::nullopt;
      }
      return L->lshr(*R);
    case Instruction::Add:
      return *L + *R;
    case Instruction::Sub:
      return *L - *R;
    default:
      return std::nullopt;
    }
  }
  if (const auto *SI = dyn_cast<SelectInst>(V)) {
    auto Cond = evalConstInt(SI->getCondition(), Depth + 1);
    if (!Cond || Cond->getBitWidth() != 1) {
      return std::nullopt;
    }
    return evalConstInt(Cond->isOne() ? SI->getTrueValue()
                                      : SI->getFalseValue(),
                        Depth + 1);
  }
  if (const auto *IC = dyn_cast<ICmpInst>(V)) {
    auto L = evalConstInt(IC->getOperand(0), Depth + 1);
    auto R = evalConstInt(IC->getOperand(1), Depth + 1);
    if (!L || !R || L->getBitWidth() != R->getBitWidth()) {
      return std::nullopt;
    }
    switch (IC->getPredicate()) {
    case ICmpInst::ICMP_EQ:
      return APInt(1, *L == *R ? 1u : 0u);
    case ICmpInst::ICMP_NE:
      return APInt(1, *L != *R ? 1u : 0u);
    default:
      return std::nullopt;
    }
  }
  return std::nullopt;
}

// Conservatively evaluates V as an unsigned 32-bit integer constant, returning
// std::nullopt if evaluation fails or the result does not fit in 32 bits.
std::optional<uint32_t> evalConstU32(const Value *V) {
  auto Res = evalConstInt(V);
  if (!Res || Res->getActiveBits() > 32) {
    return std::nullopt;
  }
  return static_cast<uint32_t>(Res->getZExtValue());
}

// Conservatively returns true if I is an OpenCL barrier builtin or lowered
// SPIR-V OpControlBarrier that synchronizes subgroup execution and acquires and
// releases memory in address space AS (Local or Global).
bool isBarrierFencingAS(const Instruction *I, unsigned AS) {
  const auto *CI = dyn_cast<CallInst>(I);
  if (!CI || !CI->getCalledFunction()) {
    return false;
  }
  const Function *Callee = CI->getCalledFunction();
  auto BT = Builtins::Lookup(const_cast<Function *>(Callee)).getType();
  if (BT == Builtins::kBarrier || BT == Builtins::kWorkGroupBarrier ||
      BT == Builtins::kSubGroupBarrier) {
    if (CI->arg_size() < 1) {
      return false;
    }
    auto Flags = evalConstU32(CI->getArgOperand(0));
    if (!Flags) {
      return false;
    }
    if (AS == AddressSpace::Local) {
      return (*Flags & 1u) != 0; // CLK_LOCAL_MEM_FENCE
    }
    if (AS == AddressSpace::Global) {
      return (*Flags & 2u) != 0; // CLK_GLOBAL_MEM_FENCE
    }
    return false;
  }
  // Under OpenCL 2.0, ReplaceOpenCLBuiltinPass runs before matrix lowering and
  // lowers barrier() to Builtins::kSpirvOp with opcode spv::OpControlBarrier
  // (operands: Opcode, ExecutionScope, MemoryScope, MemorySemantics).
  if (BT == Builtins::kSpirvOp && CI->arg_size() >= 4) {
    auto Opcode = evalConstU32(CI->getArgOperand(0));
    if (!Opcode || *Opcode != spv::OpControlBarrier) {
      return false;
    }
    auto ExecScope = evalConstU32(CI->getArgOperand(1));
    auto MemScope = evalConstU32(CI->getArgOperand(2));
    auto Sem = evalConstU32(CI->getArgOperand(3));
    auto IsAtLeastSubgroupMemScope = [](uint32_t S) {
      return S <= spv::ScopeSubgroup || S == spv::ScopeQueueFamily;
    };
    if (!ExecScope || !MemScope || !Sem || *ExecScope > spv::ScopeSubgroup ||
        !IsAtLeastSubgroupMemScope(*MemScope)) {
      return false;
    }
    const uint32_t AcqRel = spv::MemorySemanticsAcquireReleaseMask;
    if ((*Sem & AcqRel) != AcqRel &&
        ((*Sem & spv::MemorySemanticsAcquireMask) == 0 ||
         (*Sem & spv::MemorySemanticsReleaseMask) == 0)) {
      return false;
    }
    if (AS == AddressSpace::Local) {
      return (*Sem & spv::MemorySemanticsWorkgroupMemoryMask) != 0;
    }
    if (AS == AddressSpace::Global) {
      return (*Sem & spv::MemorySemanticsUniformMemoryMask) != 0;
    }
  }
  return false;
}

// Peels up to kMaxBaseObjPeelSteps of GEP, bitcast, and addrspacecast operators
// from Ptr to recover its underlying base object.
const Value *getUnderlyingBaseObj(const Value *Ptr) {
  for (unsigned Step = 0; Step < kMaxBaseObjPeelSteps; ++Step) {
    if (const auto *GEP = dyn_cast<GEPOperator>(Ptr)) {
      Ptr = GEP->getPointerOperand();
    } else if (const auto *BC = dyn_cast<BitCastOperator>(Ptr)) {
      Ptr = BC->getOperand(0);
    } else if (const auto *ASC = dyn_cast<AddrSpaceCastOperator>(Ptr)) {
      Ptr = ASC->getOperand(0);
    } else {
      break;
    }
  }
  return Ptr;
}

// Controls whether stores through a different __global kernel argument can be
// treated as non-aliasing with LoadBaseObj.
enum class GlobalArgAliasMode {
  // Assume any write to the same (or generic) address space may alias.
  kConservative,
  // Treat distinct __global kernel arguments as non-aliasing only when at least
  // one carries the noalias (restrict) attribute.
  kRequireNoAlias,
  // Assume distinct __global kernel arguments do not alias (used for forward
  // WAR checks under packed32-row-ac-col-b).
  kAssumeNonAliasing,
};

// Conservatively returns true if I may write to memory in address space AS (or
// generic) in a way that could conflict with a load from LoadBaseObj under
// AliasMode.
bool instMayWriteAS(const Instruction *I, unsigned AS, const Value *LoadBaseObj,
                    GlobalArgAliasMode AliasMode) {
  if (!I->mayWriteToMemory() || isBarrierFencingAS(I, AS)) {
    return false;
  }
  if (const auto *SI = dyn_cast<StoreInst>(I)) {
    unsigned StoreAS = SI->getPointerAddressSpace();
    if (StoreAS != AS && StoreAS != AddressSpace::Generic) {
      return false;
    }
    if (AliasMode != GlobalArgAliasMode::kConservative &&
        AS == AddressSpace::Global && StoreAS == AddressSpace::Global &&
        isa<Argument>(LoadBaseObj)) {
      const Value *StoreObj = getUnderlyingBaseObj(SI->getPointerOperand());
      if (const auto *StoreArg = dyn_cast<Argument>(StoreObj);
          StoreArg && StoreArg != LoadBaseObj) {
        if (AliasMode == GlobalArgAliasMode::kAssumeNonAliasing ||
            cast<Argument>(LoadBaseObj)->hasNoAliasAttr() ||
            StoreArg->hasNoAliasAttr()) {
          return false;
        }
      }
    }
    return true;
  }
  if (const auto *AR = dyn_cast<AtomicRMWInst>(I)) {
    unsigned PtrAS = AR->getPointerAddressSpace();
    return PtrAS == AS || PtrAS == AddressSpace::Generic;
  }
  if (const auto *AC = dyn_cast<AtomicCmpXchgInst>(I)) {
    unsigned PtrAS = AC->getPointerAddressSpace();
    return PtrAS == AS || PtrAS == AddressSpace::Generic;
  }
  if (const auto *CI = dyn_cast<CallInst>(I)) {
    if (CI->onlyAccessesInaccessibleMemory()) {
      return false;
    }
    if (const Function *Callee = CI->getCalledFunction()) {
      auto BT = Builtins::Lookup(const_cast<Function *>(Callee)).getType();
      if (SubgroupUniformityInfo::isUniformSubgroupBuiltin(BT) ||
          SubgroupUniformityInfo::isPureValueOpenCLBuiltin(BT, CI) ||
          BT == Builtins::kGetLocalId || BT == Builtins::kGetGlobalId ||
          BT == Builtins::kGetLocalLinearId ||
          BT == Builtins::kGetGlobalLinearId ||
          BT == Builtins::kIntelSubGroupBlockRead ||
          BT == Builtins::kIntelSubGroupF16F16MatrixMadK16 ||
          BT == Builtins::kIntelSubGroupI8I8MatrixMadK32 ||
          BT == Builtins::kIntelSubGroupI8U8MatrixMadK32 ||
          BT == Builtins::kIntelSubGroupU8I8MatrixMadK32 ||
          BT == Builtins::kIntelSubGroupU8U8MatrixMadK32 ||
          BT == Builtins::kGetSubGroupLocalId ||
          BT == Builtins::kSubGroupShuffle ||
          BT == Builtins::kSubGroupShuffleXor) {
        return false;
      }
    }
    return true;
  }
  return true;
}

// Outcome of scanning an instruction or basic block for conflicting writes and
// fencing barriers.
enum class BarrierScanResult { kClean, kBarrier, kMayWrite };

// Classifies a single instruction I as a fencing barrier for AS, a potential
// conflicting write, or clean.
BarrierScanResult
scanInstructionForWriteOrBarrier(const Instruction *I, unsigned AS,
                                 const Value *LoadBaseObj,
                                 GlobalArgAliasMode AliasMode) {
  if (isBarrierFencingAS(I, AS)) {
    return BarrierScanResult::kBarrier;
  }
  if (instMayWriteAS(I, AS, LoadBaseObj, AliasMode)) {
    return BarrierScanResult::kMayWrite;
  }
  return BarrierScanResult::kClean;
}

// Scans all instructions in BB in forward or reverse order and returns the
// first non-clean BarrierScanResult encountered, or kClean if none exists.
BarrierScanResult scanBlockForWriteOrBarrier(const BasicBlock *BB, unsigned AS,
                                             const Value *LoadBaseObj,
                                             bool Forward,
                                             GlobalArgAliasMode AliasMode) {
  if (Forward) {
    for (const Instruction &Inst : *BB) {
      auto Res =
          scanInstructionForWriteOrBarrier(&Inst, AS, LoadBaseObj, AliasMode);
      if (Res != BarrierScanResult::kClean) {
        return Res;
      }
    }
    return BarrierScanResult::kClean;
  }
  for (auto It = BB->rbegin(); It != BB->rend(); ++It) {
    auto Res =
        scanInstructionForWriteOrBarrier(&*It, AS, LoadBaseObj, AliasMode);
    if (Res != BarrierScanResult::kClean) {
      return Res;
    }
  }
  return BarrierScanResult::kClean;
}

// Enqueues unvisited CFG successors (if Forward) or predecessors (if !Forward)
// of BB into Worklist and marks them in Visited.
void enqueueCFGNeighbors(const BasicBlock *BB, bool Forward,
                         SmallPtrSetImpl<const BasicBlock *> &Visited,
                         SmallVectorImpl<const BasicBlock *> &Worklist) {
  if (Forward) {
    for (const BasicBlock *Succ : successors(BB)) {
      if (Visited.insert(Succ).second) {
        Worklist.push_back(Succ);
      }
    }
    return;
  }
  for (const BasicBlock *Pred : predecessors(BB)) {
    if (Visited.insert(Pred).second) {
      Worklist.push_back(Pred);
    }
  }
}

// Walks the CFG forward (WAR check) or backward (RAW check) from LI and
// conservatively returns true if no potentially conflicting write is reachable
// before a fencing barrier for AS. Returns false if more than
// kMaxRaceFreedomCFGBlocks basic blocks are visited.
bool hasNoUnsynchronizedWritesInCFG(const LoadInst *LI, unsigned AS,
                                    const Value *LoadBaseObj, bool Forward,
                                    GlobalArgAliasMode AliasMode) {
  for (const Instruction *Cur = Forward ? LI->getNextNode() : LI->getPrevNode();
       Cur; Cur = Forward ? Cur->getNextNode() : Cur->getPrevNode()) {
    auto Res =
        scanInstructionForWriteOrBarrier(Cur, AS, LoadBaseObj, AliasMode);
    if (Res == BarrierScanResult::kBarrier) {
      return true;
    }
    if (Res == BarrierScanResult::kMayWrite) {
      return false;
    }
  }

  SmallVector<const BasicBlock *, 16> Worklist;
  SmallPtrSet<const BasicBlock *, 32> Visited;
  enqueueCFGNeighbors(LI->getParent(), Forward, Visited, Worklist);
  for (size_t i = 0; i < Worklist.size(); ++i) {
    if (Visited.size() > kMaxRaceFreedomCFGBlocks) {
      return false;
    }
    const BasicBlock *BB = Worklist[i];
    auto Res =
        scanBlockForWriteOrBarrier(BB, AS, LoadBaseObj, Forward, AliasMode);
    if (Res == BarrierScanResult::kMayWrite) {
      return false;
    }
    if (Res == BarrierScanResult::kClean) {
      enqueueCFGNeighbors(BB, Forward, Visited, Worklist);
    }
  }
  return true;
}

} // namespace

namespace clspv {

bool CrossLaneLoadRaceFreedomInfo::isRaceFree(const LoadInst *LI) const {
  if (!LI || !LI->isSimple()) {
    return false;
  }
  unsigned AS = LI->getPointerAddressSpace();
  if (AS == AddressSpace::Constant) {
    return true;
  }
  if (AS != AddressSpace::Local && AS != AddressSpace::Global) {
    return false;
  }
  const Value *LoadBaseObj = getUnderlyingBaseObj(LI->getPointerOperand());
  if (const auto *GV = dyn_cast<GlobalVariable>(LoadBaseObj);
      GV && GV->isConstant()) {
    return true;
  }
  // The CFG walks below are intra-procedural: writes in callers before the
  // call or after the return are not visible, so only trust them in kernels.
  if (LI->getFunction()->getCallingConv() != CallingConv::SPIR_KERNEL) {
    return false;
  }
  // Backward CFG walk (RAW check) followed by forward CFG walk (WAR check).
  // Portable layout requires restrict (noalias) to treat distinct __global
  // kernel arguments as non-aliasing; packed32-row-ac-col-b allows distinct
  // __global arguments to skip WAR conflicts so non-restrict GEMM kernels
  // retain shuffle-free direct folding.
  GlobalArgAliasMode ForwardAliasMode =
      UsePacked32Layout ? GlobalArgAliasMode::kAssumeNonAliasing
                        : GlobalArgAliasMode::kRequireNoAlias;
  return hasNoUnsynchronizedWritesInCFG(LI, AS, LoadBaseObj, /*Forward=*/false,
                                        GlobalArgAliasMode::kConservative) &&
         hasNoUnsynchronizedWritesInCFG(LI, AS, LoadBaseObj, /*Forward=*/true,
                                        ForwardAliasMode);
}

void CrossLaneLoadRaceFreedomInfo::print(raw_ostream &OS) const {
  if (!F || F->isDeclaration()) {
    return;
  }
  OS << "CrossLaneLoadRaceFreedomInfo for function '" << F->getName()
     << "' (layout="
     << (UsePacked32Layout ? "packed32-row-ac-col-b" : "portable") << "):\n";
  bool AnyLoad = false;
  for (const BasicBlock &BB : *F) {
    bool PrintedBB = false;
    for (const Instruction &I : BB) {
      const auto *LI = dyn_cast<LoadInst>(&I);
      if (!LI) {
        continue;
      }
      if (!PrintedBB) {
        OS << "  BB ";
        BB.printAsOperand(OS, false);
        OS << ":\n";
        PrintedBB = true;
      }
      AnyLoad = true;
      OS << "    " << (isRaceFree(LI) ? "[RACE_FREE]" : "[MAY_RACE]") << I
         << "\n";
    }
  }
  if (!AnyLoad) {
    OS << "  (no loads)\n";
  }
}

AnalysisKey CrossLaneLoadRaceFreedomAnalysis::Key;

CrossLaneLoadRaceFreedomInfo
CrossLaneLoadRaceFreedomAnalysis::run(Function &F, FunctionAnalysisManager &) {
  bool UsePacked32Layout = clspv::Option::CoopMatLayout() ==
                           clspv::Option::CoopMatLayoutMode::Packed32RowACColB;
  return CrossLaneLoadRaceFreedomInfo(F, UsePacked32Layout);
}

PreservedAnalyses
CrossLaneLoadRaceFreedomPrinterPass::run(Function &F,
                                         FunctionAnalysisManager &FAM) {
  FAM.getResult<CrossLaneLoadRaceFreedomAnalysis>(F).print(OS);
  return PreservedAnalyses::all();
}

} // namespace clspv
