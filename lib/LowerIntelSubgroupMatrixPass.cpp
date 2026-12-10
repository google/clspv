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

#include "LowerIntelSubgroupMatrixPass.h"

#include <algorithm>
#include <memory>
#include <optional>
#include <tuple>

#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/DenseSet.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/PostDominators.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Operator.h"
#include "llvm/Support/MathExtras.h"

#include "Builtins.h"
#include "BuiltinsEnum.h"
#include "Constants.h"
#include "Types.h"
#include "clspv/AddressSpace.h"
#include "clspv/Option.h"
#include "spirv/unified1/spirv.hpp"

using namespace llvm;
using namespace clspv;

namespace {

// ============================================================================
// Shared IR Utilities
// ============================================================================

bool isNullConstant(Value *V) {
  auto *CV = dyn_cast<Constant>(V);
  return CV && CV->isNullValue();
}

Value *stripBitCasts(Value *V) {
  while (auto *BC = dyn_cast<BitCastInst>(V)) {
    V = BC->getOperand(0);
  }
  return V;
}

bool isSimdIdCall(Value *V) {
  auto *CI = dyn_cast<CallInst>(V);
  return CI && CI->getCalledFunction() &&
         Builtins::Lookup(CI->getCalledFunction()).getType() ==
             Builtins::kGetSubGroupLocalId;
}

bool isSingleIntIndexGEP(const GetElementPtrInst *GEP) {
  return GEP->getNumIndices() == 1 &&
         GEP->getOperand(1)->getType()->isIntegerTy();
}

CallInst *createSpirFuncCall(IRBuilder<> &B, Function *Fn,
                             ArrayRef<Value *> Args) {
  CallInst *CI = B.CreateCall(Fn, Args);
  CI->setCallingConv(CallingConv::SPIR_FUNC);
  return CI;
}

Value *scaleIndexByConstant(IRBuilder<> &B, Value *Idx, uint64_t Scale) {
  if (Scale <= 1) {
    return Idx;
  }
  Type *Ty = Idx->getType();
  if (isPowerOf2_64(Scale)) {
    return B.CreateShl(Idx, ConstantInt::get(Ty, Log2_64(Scale)));
  }
  return B.CreateMul(Idx, ConstantInt::get(Ty, Scale));
}

bool isTerminatorSubgroupUniform(Instruction *Term,
                                 function_ref<bool(Value *)> IsUniform) {
  if (auto *BI = dyn_cast<CondBrInst>(Term)) {
    return IsUniform(BI->getCondition());
  }
  if (auto *SI = dyn_cast<SwitchInst>(Term)) {
    return IsUniform(SI->getCondition());
  }
  return isa<UncondBrInst>(Term);
}

template <typename InstT>
void eraseDeadInstructions(SmallPtrSetImpl<InstT *> &Candidates) {
  bool Erased = true;
  while (Erased) {
    Erased = false;
    SmallVector<InstT *, 8> ToErase;
    for (InstT *I : Candidates) {
      if (I->use_empty()) {
        ToErase.push_back(I);
      }
    }
    for (InstT *I : ToErase) {
      Candidates.erase(I);
      I->eraseFromParent();
      Erased = true;
    }
  }
}

void eraseUnusedBitCasts(Instruction *V) {
  SmallVector<Instruction *, 4> DeadCasts;
  for (User *U : V->users()) {
    if (auto *BC = dyn_cast<BitCastInst>(U); BC && BC->use_empty()) {
      DeadCasts.push_back(BC);
    }
  }
  for (Instruction *BC : DeadCasts) {
    BC->eraseFromParent();
  }
}

// Peels constant-offset GEPs from BasePtr, accumulating the total offset in
// units of ElemBytes. If FailOnUnaligned is true, encountering a constant byte
// offset not divisible by ElemBytes aborts and returns std::nullopt; otherwise
// peeling stops before that GEP.
std::optional<std::pair<Value *, APInt>>
peelConstantOffsetGEPs(Value *BasePtr, const DataLayout &DL, unsigned IdxBits,
                       int64_t ElemBytes, bool FailOnUnaligned,
                       SmallVectorImpl<Instruction *> &PeeledGEPs) {
  APInt BaseElemOffset(IdxBits, 0);
  while (auto *GEP = dyn_cast<GetElementPtrInst>(BasePtr)) {
    APInt OffsetBytes(IdxBits, 0);
    if (!GEP->accumulateConstantOffset(DL, OffsetBytes)) {
      break;
    }
    int64_t Bytes = OffsetBytes.getSExtValue();
    if (Bytes % ElemBytes != 0) {
      if (FailOnUnaligned) {
        return std::nullopt;
      }
      break;
    }
    APInt ElemOff(IdxBits, Bytes / ElemBytes, true);
    bool Overflow = false;
    APInt NewOff = BaseElemOffset.sadd_ov(ElemOff, Overflow);
    if (Overflow) {
      break;
    }
    BasePtr = GEP->getPointerOperand();
    BaseElemOffset = NewOff;
    PeeledGEPs.push_back(GEP);
  }
  return std::make_pair(BasePtr, BaseElemOffset);
}

// ============================================================================
// Subgroup Uniformity Analysis
// ============================================================================

bool isUniformSpirvGlobal(StringRef Name) {
  return Name == "__spirv_WorkgroupSize" || Name == "__spirv_NumWorkgroups" ||
         Name == "__spirv_WorkgroupId" || Name == "__spirv_WorkDim" ||
         Name == "__spirv_GlobalOffset" || Name == "__spirv_SubgroupMaxSize";
}

bool isUniformGlobalVar(const GlobalVariable *GV) {
  StringRef Name = GV->getName();
  unsigned AS = GV->getAddressSpace();
  if (Name == "__spirv_LocalInvocationId" ||
      Name == "__spirv_GlobalInvocationId" ||
      Name == "__spirv_LocalInvocationIndex") {
    return false;
  }
  if (AS == AddressSpace::Private || AS == AddressSpace::Generic) {
    return false;
  }
  if (AS == AddressSpace::ModuleScopePrivate || AS == AddressSpace::Input) {
    return isUniformSpirvGlobal(Name);
  }
  return true;
}

struct UniformInvocationIdDims {
  bool Dim[3] = {false, false, false};

  bool isDimUniform(uint64_t D) const { return D < 3 && Dim[D]; }
  bool any() const { return Dim[0] || Dim[1] || Dim[2]; }
};

bool kernelUsesImageOrSampler(const Function *F) {
  for (const Argument &Arg : F->args()) {
    if (clspv::IsImageType(Arg.getType()) ||
        clspv::IsSamplerType(Arg.getType())) {
      return true;
    }
  }
  for (const BasicBlock &BB : *F) {
    for (const Instruction &I : BB) {
      if (clspv::IsImageType(I.getType()) ||
          clspv::IsSamplerType(I.getType())) {
        return true;
      }
      for (const Value *Op : I.operands()) {
        if (clspv::IsImageType(Op->getType()) ||
            clspv::IsSamplerType(Op->getType())) {
          return true;
        }
      }
    }
  }
  return false;
}

UniformInvocationIdDims getUniformInvocationIdDims(const Function *F,
                                                   bool UsePacked32Layout) {
  UniformInvocationIdDims Dims;
  if (!F || F->getCallingConv() != CallingConv::SPIR_KERNEL ||
      clspv::Option::NonUniformNDRangeSupported()) {
    return Dims;
  }
  const MDNode *MD = F->getMetadata("reqd_work_group_size");
  if (!MD || MD->getNumOperands() < 3) {
    return Dims;
  }
  uint64_t Sizes[3] = {0, 0, 0};
  for (unsigned d = 0; d < 3; ++d) {
    auto *CI = mdconst::dyn_extract<ConstantInt>(MD->getOperand(d));
    if (!CI || CI->isZero()) {
      return Dims;
    }
    Sizes[d] = CI->getZExtValue();
  }
  // In uniform workgroups, any dimension fixed to size 1 has local_id(d) == 0
  // across the entire workgroup regardless of subgroup walk order.
  for (unsigned d = 0; d < 3; ++d) {
    if (Sizes[d] == 1) {
      Dims.Dim[d] = true;
    }
  }
  // Under packed32-row-ac-col-b, implementations with linear X-major subgroup
  // assignment keep Y and Z uniform when X is a multiple of 16 and no images
  // or samplers trigger a 2D walk order.
  if (UsePacked32Layout && (Sizes[0] % 16) == 0 &&
      !kernelUsesImageOrSampler(F)) {
    Dims.Dim[1] = true;
    Dims.Dim[2] = true;
  }
  return Dims;
}

bool isPureValueOpenCLBuiltin(Builtins::BuiltinType BT, const CallInst *CI) {
  // Note: Clang marks OpenCL C calls convergent by default, so we classify
  // purity by builtin category (all builtins in these categories with no
  // pointer arguments are lane-independent value operations).
  bool InPureCategory =
      (BT > Builtins::kType_Integer_Start &&
       BT < Builtins::kType_Integer_End) ||
      (BT > Builtins::kType_Common_Start && BT < Builtins::kType_Common_End) ||
      (BT > Builtins::kType_Convert_Start &&
       BT < Builtins::kType_Convert_End) ||
      (BT > Builtins::kType_Geometric_Start &&
       BT < Builtins::kType_Geometric_End) ||
      (BT > Builtins::kType_Math_Start && BT < Builtins::kType_Math_End) ||
      (BT > Builtins::kType_Relational_Start &&
       BT < Builtins::kType_Relational_End);
  if (!InPureCategory) {
    return false;
  }
  for (const Value *Arg : CI->args()) {
    if (Arg->getType()->isPointerTy()) {
      return false;
    }
  }
  return true;
}

bool isUniformLocalOrGlobalIdCall(const CallInst *CI,
                                  const UniformInvocationIdDims &UniformDims) {
  if (!UniformDims.any() || CI->arg_size() < 1) {
    return false;
  }
  auto *Dim = dyn_cast<ConstantInt>(CI->getArgOperand(0));
  return Dim && Dim->getBitWidth() <= 64 &&
         UniformDims.isDimUniform(Dim->getZExtValue());
}

bool isUniformInvocationIdLoad(const LoadInst *LI, const Module &M,
                               const UniformInvocationIdDims &UniformDims) {
  if (!UniformDims.any()) {
    return false;
  }
  auto *GEP = dyn_cast<GEPOperator>(LI->getPointerOperand());
  if (!GEP) {
    return false;
  }
  auto *GV = dyn_cast<GlobalVariable>(GEP->getPointerOperand());
  if (!GV) {
    return false;
  }
  StringRef Name = GV->getName();
  if (Name != "__spirv_LocalInvocationId" &&
      Name != "__spirv_GlobalInvocationId") {
    return false;
  }
  const DataLayout &DL = M.getDataLayout();
  APInt OffsetBytes(DL.getIndexTypeSizeInBits(GEP->getType()), 0);
  if (!GEP->accumulateConstantOffset(DL, OffsetBytes)) {
    return false;
  }
  int64_t Off = OffsetBytes.getSExtValue();
  if (Off == 0) {
    return UniformDims.isDimUniform(0);
  }
  if (Off == 4) {
    return UniformDims.isDimUniform(1);
  }
  if (Off == 8) {
    return UniformDims.isDimUniform(2);
  }
  return false;
}

std::optional<bool>
isUniformInvocationIdExtract(const ExtractElementInst *EEI,
                             const UniformInvocationIdDims &UniformDims) {
  auto *LI = dyn_cast<LoadInst>(EEI->getVectorOperand());
  if (!LI) {
    return std::nullopt;
  }
  auto *GV = dyn_cast<GlobalVariable>(LI->getPointerOperand());
  if (!GV) {
    return std::nullopt;
  }
  StringRef Name = GV->getName();
  if (Name != "__spirv_LocalInvocationId" &&
      Name != "__spirv_GlobalInvocationId") {
    return std::nullopt;
  }
  auto *Idx = dyn_cast<ConstantInt>(EEI->getIndexOperand());
  return Idx && Idx->getBitWidth() <= 64 &&
         UniformDims.isDimUniform(Idx->getZExtValue());
}

// Walks backwards from Seeds until reaching RootBB or StopBB and verifies that
// every non-reconverged branch/switch terminator along the path has a
// subgroup-uniform condition.
bool isRegionControlFlowUniform(BasicBlock *RootBB, BasicBlock *StopBB,
                                BasicBlock *PostDomTarget,
                                ArrayRef<BasicBlock *> Seeds,
                                bool RequireDomByRoot, bool AlwaysCheckSeedTerm,
                                DominatorTree &DT, PostDominatorTree &PDT,
                                function_ref<bool(Value *)> IsUniform) {
  SmallVector<BasicBlock *, 8> Worklist;
  SmallPtrSet<BasicBlock *, 16> Visited;
  SmallPtrSet<BasicBlock *, 8> SeedSet;
  for (BasicBlock *Seed : Seeds) {
    if (DT.isReachableFromEntry(Seed) && Visited.insert(Seed).second) {
      Worklist.push_back(Seed);
      SeedSet.insert(Seed);
    }
  }
  for (size_t w = 0; w < Worklist.size(); ++w) {
    if (Visited.size() > 32) {
      return false;
    }
    BasicBlock *Cur = Worklist[w];
    if (RequireDomByRoot && !DT.dominates(RootBB, Cur)) {
      return false;
    }
    bool CheckTerm =
        (AlwaysCheckSeedTerm && SeedSet.count(Cur)) ||
        (!AlwaysCheckSeedTerm && (Cur == RootBB || Cur == StopBB)) ||
        !PDT.dominates(PostDomTarget, Cur);
    if (CheckTerm &&
        !isTerminatorSubgroupUniform(Cur->getTerminator(), IsUniform)) {
      return false;
    }
    if (Cur == RootBB || Cur == StopBB) {
      continue;
    }
    for (BasicBlock *Pred : predecessors(Cur)) {
      if (DT.isReachableFromEntry(Pred) && Visited.insert(Pred).second) {
        Worklist.push_back(Pred);
      }
    }
  }
  return true;
}

bool checkPhiControlFlowUniform(PHINode *PN, DominatorTree &DT,
                                PostDominatorTree &PDT,
                                function_ref<bool(Value *)> IsUniform) {
  BasicBlock *BB = PN->getParent();
  if (!DT.isReachableFromEntry(BB)) {
    return false;
  }
  DomTreeNode *Node = DT.getNode(BB);
  if (!Node || !Node->getIDom()) {
    return false;
  }
  BasicBlock *IDomBB = Node->getIDom()->getBlock();
  SmallPtrSet<BasicBlock *, 8> SeenInBBs;
  for (unsigned i = 0; i < PN->getNumIncomingValues(); ++i) {
    BasicBlock *InBB = PN->getIncomingBlock(i);
    if (!DT.isReachableFromEntry(InBB) || !SeenInBBs.insert(InBB).second) {
      continue;
    }
    if (!isRegionControlFlowUniform(IDomBB, BB, InBB, {InBB},
                                    /*RequireDomByRoot=*/false,
                                    /*AlwaysCheckSeedTerm=*/true, DT, PDT,
                                    IsUniform)) {
      return false;
    }
  }
  return true;
}

bool isControlFlowSubgroupUniform(BasicBlock *FromBB, BasicBlock *ToBB,
                                  DominatorTree &DT, PostDominatorTree &PDT,
                                  function_ref<bool(Value *)> IsUniform) {
  if (FromBB == ToBB) {
    return true;
  }
  if (!DT.isReachableFromEntry(ToBB) || !DT.dominates(FromBB, ToBB)) {
    return false;
  }
  SmallVector<BasicBlock *, 8> Preds(predecessors(ToBB));
  return isRegionControlFlowUniform(FromBB, ToBB, ToBB, Preds,
                                    /*RequireDomByRoot=*/true,
                                    /*AlwaysCheckSeedTerm=*/false, DT, PDT,
                                    IsUniform);
}

bool isUniformSubgroupBuiltin(Builtins::BuiltinType BT) {
  switch (BT) {
  case Builtins::kGetGroupId:
  case Builtins::kGetNumGroups:
  case Builtins::kGetLocalSize:
  case Builtins::kGetGlobalSize:
  case Builtins::kGetGlobalOffset:
  case Builtins::kGetEnqueuedLocalSize:
  case Builtins::kGetEnqueuedNumSubGroups:
  case Builtins::kGetWorkDim:
  case Builtins::kGetSubGroupId:
  case Builtins::kGetNumSubGroups:
  case Builtins::kGetSubGroupSize:
  case Builtins::kGetMaxSubGroupSize:
    return true;
  default:
    return false;
  }
}

bool isUniformLoadAddressSpace(unsigned AS) {
  return AS == AddressSpace::Global || AS == AddressSpace::Constant ||
         AS == AddressSpace::Local || AS == AddressSpace::Uniform ||
         AS == AddressSpace::PushConstant ||
         AS == AddressSpace::StorageBuffer ||
         AS == AddressSpace::ModuleScopePrivate || AS == AddressSpace::Input;
}

// Conservative subgroup-uniformity checker for loop and branch conditions.
struct SubgroupUniformChecker {
  const Module &M;
  UniformInvocationIdDims UniformDims;
  DominatorTree &DT;
  PostDominatorTree &PDT;
  DenseMap<Value *, int> Memo = {};
  unsigned Budget = 128;

  bool record(Value *V, bool Uniform);
  bool checkAllOperands(User *U);
  bool checkCall(CallInst *CI);
  bool checkExtractElement(ExtractElementInst *EEI);
  bool checkLoad(LoadInst *LI);
  bool checkPhi(PHINode *PN);
  bool check(Value *V);
};

bool SubgroupUniformChecker::record(Value *V, bool Uniform) {
  Memo[V] = Uniform ? 1 : -1;
  return Uniform;
}

bool SubgroupUniformChecker::checkAllOperands(User *U) {
  Memo[U] = 0;
  for (Value *Op : U->operands()) {
    if (!check(Op)) {
      return record(U, false);
    }
  }
  return record(U, true);
}

bool SubgroupUniformChecker::checkCall(CallInst *CI) {
  Function *Callee = CI->getCalledFunction();
  if (!Callee) {
    return record(CI, false);
  }
  auto BT = Builtins::Lookup(Callee).getType();
  if (BT == Builtins::kGetLocalId || BT == Builtins::kGetGlobalId) {
    return record(CI, isUniformLocalOrGlobalIdCall(CI, UniformDims));
  }
  bool Allowed = isUniformSubgroupBuiltin(BT) ||
                 isPureValueOpenCLBuiltin(BT, CI) ||
                 (isa<IntrinsicInst>(CI) && CI->doesNotAccessMemory() &&
                  !CI->isConvergent());
  if (!Allowed) {
    return record(CI, false);
  }
  Memo[CI] = 0;
  for (Value *Arg : CI->args()) {
    if (!check(Arg)) {
      return record(CI, false);
    }
  }
  return record(CI, true);
}

bool SubgroupUniformChecker::checkExtractElement(ExtractElementInst *EEI) {
  if (auto IdUniform = isUniformInvocationIdExtract(EEI, UniformDims)) {
    return record(EEI, *IdUniform);
  }
  Memo[EEI] = 0;
  return record(EEI, check(EEI->getVectorOperand()) &&
                         check(EEI->getIndexOperand()));
}

bool SubgroupUniformChecker::checkLoad(LoadInst *LI) {
  if (!LI->isSimple()) {
    return record(LI, false);
  }
  if (isUniformInvocationIdLoad(LI, M, UniformDims)) {
    return record(LI, true);
  }
  if (!isUniformLoadAddressSpace(LI->getPointerAddressSpace())) {
    return record(LI, false);
  }
  Memo[LI] = 0;
  return record(LI, check(LI->getPointerOperand()));
}

bool SubgroupUniformChecker::checkPhi(PHINode *PN) {
  Memo[PN] = 0;
  for (unsigned i = 0; i < PN->getNumIncomingValues(); ++i) {
    if (!check(PN->getIncomingValue(i))) {
      return record(PN, false);
    }
  }
  bool Uniform = checkPhiControlFlowUniform(
      PN, DT, PDT, [&](Value *Cond) { return check(Cond); });
  return record(PN, Uniform);
}

bool SubgroupUniformChecker::check(Value *V) {
  if (auto It = Memo.find(V); It != Memo.end()) {
    return It->second >= 0;
  }
  if (Budget == 0) {
    return false;
  }
  --Budget;

  if (auto *GV = dyn_cast<GlobalVariable>(V)) {
    return record(V, isUniformGlobalVar(GV));
  }
  if (isa<ConstantData>(V) || isa<Function>(V)) {
    return record(V, true);
  }
  if (auto *CE = dyn_cast<ConstantExpr>(V)) {
    return checkAllOperands(CE);
  }
  if (auto *Arg = dyn_cast<Argument>(V)) {
    bool Uniform = Arg->getParent() && Arg->getParent()->getCallingConv() ==
                                           CallingConv::SPIR_KERNEL;
    return record(V, Uniform);
  }
  if (auto *CI = dyn_cast<CallInst>(V)) {
    return checkCall(CI);
  }
  if (auto *EEI = dyn_cast<ExtractElementInst>(V)) {
    return checkExtractElement(EEI);
  }
  if (auto *LI = dyn_cast<LoadInst>(V)) {
    return checkLoad(LI);
  }
  if (auto *PN = dyn_cast<PHINode>(V)) {
    return checkPhi(PN);
  }
  if (isa<BinaryOperator>(V) || isa<CastInst>(V) || isa<GetElementPtrInst>(V) ||
      isa<SelectInst>(V) || isa<FreezeInst>(V) || isa<ExtractValueInst>(V) ||
      isa<CmpInst>(V)) {
    return checkAllOperands(cast<Instruction>(V));
  }
  return record(V, false);
}

bool isSubgroupUniform(Value *Root, Function *CallerFn, DominatorTree &DT,
                       PostDominatorTree &PDT, bool UsePacked32Layout) {
  SubgroupUniformChecker Checker{
      *CallerFn->getParent(),
      getUniformInvocationIdDims(CallerFn, UsePacked32Layout), DT, PDT};
  return Checker.check(Root);
}

// ============================================================================
// Memory Race-Freedom Analysis for Cross-Lane Loads
// ============================================================================

std::optional<uint32_t> evalConstU32(Value *V, unsigned Depth = 0) {
  if (Depth > 12) {
    return std::nullopt;
  }
  if (auto *CI = dyn_cast<ConstantInt>(V)) {
    return static_cast<uint32_t>(CI->getZExtValue());
  }
  if (auto *BO = dyn_cast<BinaryOperator>(V)) {
    auto L = evalConstU32(BO->getOperand(0), Depth + 1);
    auto R = evalConstU32(BO->getOperand(1), Depth + 1);
    if (!L || !R) {
      return std::nullopt;
    }
    switch (BO->getOpcode()) {
    case Instruction::And:
      return *L & *R;
    case Instruction::Or:
      return *L | *R;
    case Instruction::Xor:
      return *L ^ *R;
    case Instruction::Shl:
      return (*R < 32) ? (*L << *R) : 0u;
    case Instruction::LShr:
      return (*R < 32) ? (*L >> *R) : 0u;
    case Instruction::Add:
      return *L + *R;
    case Instruction::Sub:
      return *L - *R;
    default:
      return std::nullopt;
    }
  }
  if (auto *SI = dyn_cast<SelectInst>(V)) {
    auto Cond = evalConstU32(SI->getCondition(), Depth + 1);
    if (!Cond) {
      return std::nullopt;
    }
    return evalConstU32(*Cond ? SI->getTrueValue() : SI->getFalseValue(),
                        Depth + 1);
  }
  if (auto *IC = dyn_cast<ICmpInst>(V)) {
    auto L = evalConstU32(IC->getOperand(0), Depth + 1);
    auto R = evalConstU32(IC->getOperand(1), Depth + 1);
    if (!L || !R) {
      return std::nullopt;
    }
    switch (IC->getPredicate()) {
    case ICmpInst::ICMP_EQ:
      return (*L == *R) ? 1u : 0u;
    case ICmpInst::ICMP_NE:
      return (*L != *R) ? 1u : 0u;
    default:
      return std::nullopt;
    }
  }
  return std::nullopt;
}

bool isBarrierFencingAS(const Instruction *I, unsigned AS) {
  auto *CI = dyn_cast<CallInst>(I);
  if (!CI || !CI->getCalledFunction()) {
    return false;
  }
  Function *Callee = CI->getCalledFunction();
  auto BT = Builtins::Lookup(Callee).getType();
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
  // Under OpenCL 2.0, ReplaceOpenCLBuiltinPass runs before this pass and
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

const Value *getUnderlyingBaseObj(const Value *Ptr) {
  for (unsigned Step = 0; Step < 32; ++Step) {
    if (auto *GEP = dyn_cast<GEPOperator>(Ptr)) {
      Ptr = GEP->getPointerOperand();
    } else if (auto *BC = dyn_cast<BitCastOperator>(Ptr)) {
      Ptr = BC->getOperand(0);
    } else if (auto *ASC = dyn_cast<AddrSpaceCastOperator>(Ptr)) {
      Ptr = ASC->getOperand(0);
    } else {
      break;
    }
  }
  return Ptr;
}

enum class GlobalArgAliasMode {
  Conservative,
  RequireNoAlias,
  AssumeNonAliasing,
};

bool instMayWriteAS(const Instruction *I, unsigned AS, const Value *LoadBaseObj,
                    GlobalArgAliasMode AliasMode) {
  if (!I->mayWriteToMemory() || isBarrierFencingAS(I, AS)) {
    return false;
  }
  if (auto *SI = dyn_cast<StoreInst>(I)) {
    unsigned StoreAS = SI->getPointerAddressSpace();
    if (StoreAS != AS && StoreAS != AddressSpace::Generic) {
      return false;
    }
    if (AliasMode != GlobalArgAliasMode::Conservative &&
        AS == AddressSpace::Global && StoreAS == AddressSpace::Global &&
        isa<Argument>(LoadBaseObj)) {
      const Value *StoreObj = getUnderlyingBaseObj(SI->getPointerOperand());
      if (const auto *StoreArg = dyn_cast<Argument>(StoreObj);
          StoreArg && StoreArg != LoadBaseObj) {
        if (AliasMode == GlobalArgAliasMode::AssumeNonAliasing ||
            cast<Argument>(LoadBaseObj)->hasNoAliasAttr() ||
            StoreArg->hasNoAliasAttr()) {
          return false;
        }
      }
    }
    return true;
  }
  if (auto *AR = dyn_cast<AtomicRMWInst>(I)) {
    unsigned PtrAS = AR->getPointerAddressSpace();
    return PtrAS == AS || PtrAS == AddressSpace::Generic;
  }
  if (auto *AC = dyn_cast<AtomicCmpXchgInst>(I)) {
    unsigned PtrAS = AC->getPointerAddressSpace();
    return PtrAS == AS || PtrAS == AddressSpace::Generic;
  }
  if (auto *CI = dyn_cast<CallInst>(I)) {
    if (CI->onlyAccessesInaccessibleMemory()) {
      return false;
    }
    if (Function *Callee = CI->getCalledFunction()) {
      auto BT = Builtins::Lookup(Callee).getType();
      if (isUniformSubgroupBuiltin(BT) || isPureValueOpenCLBuiltin(BT, CI) ||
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

enum class BarrierScanResult { Clean, Barrier, MayWrite };

BarrierScanResult
scanInstructionForWriteOrBarrier(const Instruction *I, unsigned AS,
                                 const Value *LoadBaseObj,
                                 GlobalArgAliasMode AliasMode) {
  if (isBarrierFencingAS(I, AS)) {
    return BarrierScanResult::Barrier;
  }
  if (instMayWriteAS(I, AS, LoadBaseObj, AliasMode)) {
    return BarrierScanResult::MayWrite;
  }
  return BarrierScanResult::Clean;
}

BarrierScanResult scanBlockForWriteOrBarrier(BasicBlock *BB, unsigned AS,
                                             const Value *LoadBaseObj,
                                             bool Forward,
                                             GlobalArgAliasMode AliasMode) {
  if (Forward) {
    for (const Instruction &Inst : *BB) {
      auto Res =
          scanInstructionForWriteOrBarrier(&Inst, AS, LoadBaseObj, AliasMode);
      if (Res != BarrierScanResult::Clean) {
        return Res;
      }
    }
    return BarrierScanResult::Clean;
  }
  for (auto It = BB->rbegin(); It != BB->rend(); ++It) {
    auto Res =
        scanInstructionForWriteOrBarrier(&*It, AS, LoadBaseObj, AliasMode);
    if (Res != BarrierScanResult::Clean) {
      return Res;
    }
  }
  return BarrierScanResult::Clean;
}

void enqueueCFGNeighbors(BasicBlock *BB, bool Forward,
                         SmallPtrSetImpl<BasicBlock *> &Visited,
                         SmallVectorImpl<BasicBlock *> &Worklist) {
  if (Forward) {
    for (BasicBlock *Succ : successors(BB)) {
      if (Visited.insert(Succ).second) {
        Worklist.push_back(Succ);
      }
    }
    return;
  }
  for (BasicBlock *Pred : predecessors(BB)) {
    if (Visited.insert(Pred).second) {
      Worklist.push_back(Pred);
    }
  }
}

bool hasNoUnsynchronizedWritesInCFG(LoadInst *LI, unsigned AS,
                                    const Value *LoadBaseObj, bool Forward,
                                    GlobalArgAliasMode AliasMode) {
  for (const Instruction *Cur = Forward ? LI->getNextNode() : LI->getPrevNode();
       Cur; Cur = Forward ? Cur->getNextNode() : Cur->getPrevNode()) {
    auto Res =
        scanInstructionForWriteOrBarrier(Cur, AS, LoadBaseObj, AliasMode);
    if (Res == BarrierScanResult::Barrier) {
      return true;
    }
    if (Res == BarrierScanResult::MayWrite) {
      return false;
    }
  }

  SmallVector<BasicBlock *, 16> Worklist;
  SmallPtrSet<BasicBlock *, 32> Visited;
  enqueueCFGNeighbors(LI->getParent(), Forward, Visited, Worklist);
  for (size_t i = 0; i < Worklist.size(); ++i) {
    if (Visited.size() > 64) {
      return false;
    }
    BasicBlock *BB = Worklist[i];
    auto Res =
        scanBlockForWriteOrBarrier(BB, AS, LoadBaseObj, Forward, AliasMode);
    if (Res == BarrierScanResult::MayWrite) {
      return false;
    }
    if (Res == BarrierScanResult::Clean) {
      enqueueCFGNeighbors(BB, Forward, Visited, Worklist);
    }
  }
  return true;
}

bool isMemoryRaceFreeForCrossLaneLoad(LoadInst *LI, bool UsePacked32Layout) {
  unsigned AS = LI->getPointerAddressSpace();
  if (AS == AddressSpace::Constant) {
    return true;
  }
  if (AS != AddressSpace::Local && AS != AddressSpace::Global) {
    return false;
  }
  const Value *LoadBaseObj = getUnderlyingBaseObj(LI->getPointerOperand());
  if (auto *GV = dyn_cast<GlobalVariable>(LoadBaseObj);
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
      UsePacked32Layout ? GlobalArgAliasMode::AssumeNonAliasing
                        : GlobalArgAliasMode::RequireNoAlias;
  return hasNoUnsynchronizedWritesInCFG(LI, AS, LoadBaseObj, /*Forward=*/false,
                                        GlobalArgAliasMode::Conservative) &&
         hasNoUnsynchronizedWritesInCFG(LI, AS, LoadBaseObj, /*Forward=*/true,
                                        ForwardAliasMode);
}

// ============================================================================
// Loop Pointer PHI Lowering
// ============================================================================

Value *peelSingleIntIndexGEPsForElemType(Value *InV, Type *&ElemTy) {
  while (auto *IGEP = dyn_cast<GetElementPtrInst>(InV)) {
    if (!isSingleIntIndexGEP(IGEP)) {
      break;
    }
    if (!ElemTy && !IGEP->getSourceElementType()->isIntegerTy(8)) {
      ElemTy = IGEP->getSourceElementType();
    }
    InV = IGEP->getPointerOperand();
  }
  return InV;
}

Type *inferLoopPtrPhiElemType(PHINode *StartPhi, Type *HintElemTy) {
  Type *ElemTy = nullptr;
  SmallVector<PHINode *, 8> Worklist = {StartPhi};
  SmallPtrSet<PHINode *, 8> SeenPhis = {StartPhi};
  for (size_t idx = 0; idx < Worklist.size(); ++idx) {
    PHINode *P = Worklist[idx];
    for (unsigned i = 0; i < P->getNumIncomingValues(); ++i) {
      Value *InV =
          peelSingleIntIndexGEPsForElemType(P->getIncomingValue(i), ElemTy);
      if (auto *InP = dyn_cast<PHINode>(InV);
          InP && SeenPhis.insert(InP).second) {
        Worklist.push_back(InP);
      }
    }
  }
  if (ElemTy) {
    return ElemTy;
  }
  for (PHINode *P : Worklist) {
    for (unsigned i = 0; i < P->getNumIncomingValues(); ++i) {
      if (auto *IGEP = dyn_cast<GetElementPtrInst>(P->getIncomingValue(i));
          IGEP && isSingleIntIndexGEP(IGEP)) {
        return IGEP->getSourceElementType();
      }
    }
  }
  return HintElemTy;
}

bool isCompatibleLoopPtrGEP(GetElementPtrInst *IGEP, Type *ElemTy,
                            unsigned IdxBits, int64_t ElemBytes,
                            const DataLayout &DL) {
  if (!isSingleIntIndexGEP(IGEP)) {
    return false;
  }
  if (IGEP->getSourceElementType() == ElemTy) {
    return true;
  }
  if (!IGEP->getSourceElementType()->isIntegerTy(8)) {
    return false;
  }
  APInt OffsetBytes(IdxBits, 0);
  return IGEP->accumulateConstantOffset(DL, OffsetBytes) &&
         OffsetBytes.getSExtValue() % ElemBytes == 0;
}

struct LoopPtrPhiWeb {
  SmallVector<PHINode *, 8> WebPhis;
  SmallPtrSet<GetElementPtrInst *, 16> WebGEPs;
  Value *CommonBasePtr = nullptr;
  bool AllInBounds = true;
};

Value *peelCompatibleLoopPtrGEPs(Value *InV, Type *ElemTy, unsigned IdxBits,
                                 int64_t ElemBytes, const DataLayout &DL,
                                 LoopPtrPhiWeb &Web) {
  while (auto *IGEP = dyn_cast<GetElementPtrInst>(InV)) {
    if (!isCompatibleLoopPtrGEP(IGEP, ElemTy, IdxBits, ElemBytes, DL)) {
      break;
    }
    Web.WebGEPs.insert(IGEP);
    Web.AllInBounds &= IGEP->isInBounds();
    InV = IGEP->getPointerOperand();
  }
  return InV;
}

bool basePtrDominatesWebPhis(Value *CommonBasePtr, ArrayRef<PHINode *> WebPhis,
                             DominatorTree &DT) {
  if (isa<Argument>(CommonBasePtr) || isa<GlobalValue>(CommonBasePtr)) {
    return true;
  }
  auto *BaseInst = dyn_cast<Instruction>(CommonBasePtr);
  if (!BaseInst) {
    return false;
  }
  for (PHINode *P : WebPhis) {
    if (BaseInst->getParent() == P->getParent() ||
        !DT.dominates(BaseInst->getParent(), P->getParent())) {
      return false;
    }
  }
  return true;
}

std::optional<LoopPtrPhiWeb>
collectLoopPtrPhiWeb(PHINode *StartPhi, Type *ElemTy, unsigned IdxBits,
                     int64_t ElemBytes, const DataLayout &DL,
                     DominatorTree &DT) {
  LoopPtrPhiWeb Web;
  SmallVector<PHINode *, 8> Worklist = {StartPhi};
  SmallPtrSet<PHINode *, 8> VisitedPhis = {StartPhi};
  Web.WebPhis.push_back(StartPhi);

  for (size_t idx = 0; idx < Worklist.size(); ++idx) {
    PHINode *P = Worklist[idx];
    if (P->getNumIncomingValues() == 0) {
      return std::nullopt;
    }
    for (unsigned i = 0; i < P->getNumIncomingValues(); ++i) {
      Value *InV = peelCompatibleLoopPtrGEPs(P->getIncomingValue(i), ElemTy,
                                             IdxBits, ElemBytes, DL, Web);
      if (auto *InP = dyn_cast<PHINode>(InV)) {
        if (VisitedPhis.insert(InP).second) {
          Worklist.push_back(InP);
          Web.WebPhis.push_back(InP);
        }
        continue;
      }
      if (!Web.CommonBasePtr) {
        Web.CommonBasePtr = InV;
      } else if (Web.CommonBasePtr != InV) {
        return std::nullopt;
      }
    }
  }

  if (!Web.CommonBasePtr ||
      !basePtrDominatesWebPhis(Web.CommonBasePtr, Web.WebPhis, DT)) {
    return std::nullopt;
  }
  return Web;
}

Value *computeLoopPtrPhiOffset(
    Value *V, const SmallPtrSetImpl<GetElementPtrInst *> &WebGEPs,
    const DenseMap<PHINode *, PHINode *> &PhiIdxMap,
    DenseMap<GetElementPtrInst *, Value *> &GEPOffsetMap, Type *ElemTy,
    Type *IdxTy, unsigned IdxBits, int64_t ElemBytes, const DataLayout &DL) {
  SmallVector<GetElementPtrInst *, 4> GEPChain;
  Value *CurV = V;
  while (auto *G = dyn_cast<GetElementPtrInst>(CurV)) {
    if (!WebGEPs.count(G)) {
      break;
    }
    GEPChain.push_back(G);
    CurV = G->getPointerOperand();
  }
  Value *CurOff = nullptr;
  if (auto *P = dyn_cast<PHINode>(CurV)) {
    CurOff = PhiIdxMap.lookup(P);
  }
  for (auto It = GEPChain.rbegin(); It != GEPChain.rend(); ++It) {
    GetElementPtrInst *G = *It;
    if (auto MapIt = GEPOffsetMap.find(G); MapIt != GEPOffsetMap.end()) {
      CurOff = MapIt->second;
      continue;
    }
    IRBuilder<> GB(G);
    Value *Idx = nullptr;
    if (G->getSourceElementType() == ElemTy) {
      Idx = GB.CreateSExtOrTrunc(G->getOperand(1), IdxTy);
    } else {
      APInt OffsetBytes(IdxBits, 0);
      G->accumulateConstantOffset(DL, OffsetBytes);
      Idx =
          ConstantInt::getSigned(IdxTy, OffsetBytes.getSExtValue() / ElemBytes);
    }
    CurOff = CurOff ? GB.CreateAdd(CurOff, Idx) : Idx;
    GEPOffsetMap[G] = CurOff;
  }
  return CurOff ? CurOff : ConstantInt::get(IdxTy, 0);
}

// Lowers a loop pointer PHI web (e.g., `weights_offset += stride`) into an
// integer index PHI + single base-pointer GEP so clspv avoids VariablePointers
// and 64-bit stateless addressing.
void tryLowerLoopPtrPhi(Value *PtrVal, Module &M, DominatorTree &DT,
                        SmallPtrSetImpl<Instruction *> &DeadPtrCandidates) {
  Value *Cur = PtrVal;
  Type *HintElemTy = nullptr;
  while (auto *GEP = dyn_cast<GetElementPtrInst>(Cur)) {
    if (!HintElemTy) {
      HintElemTy = GEP->getSourceElementType();
    }
    Cur = GEP->getPointerOperand();
  }
  auto *StartPhi = dyn_cast<PHINode>(Cur);
  if (!StartPhi || !StartPhi->getType()->isPointerTy()) {
    return;
  }

  const DataLayout &DL = M.getDataLayout();
  unsigned IdxBits = DL.getIndexTypeSizeInBits(StartPhi->getType());
  Type *IdxTy = IntegerType::get(M.getContext(), IdxBits);

  Type *ElemTy = inferLoopPtrPhiElemType(StartPhi, HintElemTy);
  if (!ElemTy || !ElemTy->isSized()) {
    return;
  }
  int64_t ElemBytes = static_cast<int64_t>(DL.getTypeAllocSize(ElemTy));
  if (ElemBytes <= 0) {
    return;
  }

  auto WebOpt =
      collectLoopPtrPhiWeb(StartPhi, ElemTy, IdxBits, ElemBytes, DL, DT);
  if (!WebOpt) {
    return;
  }
  LoopPtrPhiWeb &Web = *WebOpt;

  DenseMap<PHINode *, PHINode *> PhiIdxMap;
  for (PHINode *P : Web.WebPhis) {
    IRBuilder<> PhiB(P);
    PhiIdxMap[P] = PhiB.CreatePHI(IdxTy, P->getNumIncomingValues());
  }

  DenseMap<GetElementPtrInst *, Value *> GEPOffsetMap;
  for (PHINode *P : Web.WebPhis) {
    PHINode *IdxPhi = PhiIdxMap[P];
    for (unsigned i = 0; i < P->getNumIncomingValues(); ++i) {
      Value *Off = computeLoopPtrPhiOffset(P->getIncomingValue(i), Web.WebGEPs,
                                           PhiIdxMap, GEPOffsetMap, ElemTy,
                                           IdxTy, IdxBits, ElemBytes, DL);
      IdxPhi->addIncoming(Off, P->getIncomingBlock(i));
    }
  }

  for (PHINode *P : Web.WebPhis) {
    IRBuilder<> GEPB(&*P->getParent()->getFirstInsertionPt());
    Value *NewPtr = GEPB.CreateGEP(ElemTy, Web.CommonBasePtr, PhiIdxMap[P]);
    if (Web.AllInBounds && !Web.WebGEPs.empty()) {
      cast<GetElementPtrInst>(NewPtr)->setIsInBounds(true);
    }
    DeadPtrCandidates.insert(cast<Instruction>(NewPtr));
    P->replaceAllUsesWith(NewPtr);
  }
  for (PHINode *P : Web.WebPhis) {
    DeadPtrCandidates.erase(P);
    P->eraseFromParent();
  }

  // Erase now-dead WebGEPs immediately so downstream analyses see the clean
  // base-pointer GEP without lingering pointer-PHI uses. Remove them from
  // DeadPtrCandidates first so freeing dead GEPs cannot leave dangling
  // pointers in the caller's set.
  for (GetElementPtrInst *G : Web.WebGEPs) {
    DeadPtrCandidates.erase(G);
  }
  eraseDeadInstructions(Web.WebGEPs);
  for (GetElementPtrInst *G : Web.WebGEPs) {
    DeadPtrCandidates.insert(G);
  }
}

// ============================================================================
// PHI Reachability & Subgroup Block-Read Lowering
// ============================================================================

// Prunes candidate PHIs that are not both reachable forward from ForwardSeeds
// and backward from BackwardSeeds within the candidate set.
bool pruneUnreachablePhis(ArrayRef<PHINode *> PhiOrder,
                          function_ref<bool(PHINode *)> IsCandidate,
                          ArrayRef<PHINode *> ForwardSeeds,
                          ArrayRef<PHINode *> BackwardSeeds,
                          function_ref<void(PHINode *)> OnErase) {
  DenseSet<PHINode *> Forward;
  SmallVector<PHINode *, 8> Worklist;
  for (PHINode *P : ForwardSeeds) {
    if (IsCandidate(P) && Forward.insert(P).second) {
      Worklist.push_back(P);
    }
  }
  for (size_t i = 0; i < Worklist.size(); ++i) {
    for (User *U : Worklist[i]->users()) {
      if (auto *P = dyn_cast<PHINode>(U);
          P && IsCandidate(P) && Forward.insert(P).second) {
        Worklist.push_back(P);
      }
    }
  }

  DenseSet<PHINode *> Backward;
  Worklist.clear();
  for (PHINode *P : BackwardSeeds) {
    if (Forward.count(P) && Backward.insert(P).second) {
      Worklist.push_back(P);
    }
  }
  for (size_t i = 0; i < Worklist.size(); ++i) {
    PHINode *P = Worklist[i];
    for (unsigned k = 0; k < P->getNumIncomingValues(); ++k) {
      if (auto *InP = dyn_cast<PHINode>(P->getIncomingValue(k));
          InP && Forward.count(InP) && Backward.insert(InP).second) {
        Worklist.push_back(InP);
      }
    }
  }

  bool Removed = false;
  for (PHINode *Phi : PhiOrder) {
    if (IsCandidate(Phi) && !Backward.count(Phi)) {
      OnErase(Phi);
      Removed = true;
    }
  }
  return Removed;
}

Function *getOrCreateSubGroupBuiltin(Module &M, StringRef Name, Type *RetTy,
                                     ArrayRef<Type *> ParamTys) {
  Function *Fn = M.getFunction(Name);
  if (!Fn) {
    auto *FTy = FunctionType::get(RetTy, ParamTys, false);
    Fn = Function::Create(FTy, GlobalValue::ExternalLinkage, Name, &M);
    Fn->setCallingConv(CallingConv::SPIR_FUNC);
  }
  if (Fn->isDeclaration()) {
    Fn->setMemoryEffects(MemoryEffects::none());
    Fn->addFnAttr(Attribute::NoUnwind);
    Fn->addFnAttr(Attribute::WillReturn);
    Fn->addFnAttr(Attribute::Convergent);
  }
  return Fn;
}

GlobalVariable *getOrCreateMaxSubgroupSizeGlobal(Module &M, Type *Int32Ty) {
  GlobalVariable *GV = M.getGlobalVariable("__spirv_SubgroupMaxSize");
  if (!GV) {
    GV = new GlobalVariable(M, Int32Ty, false, GlobalValue::ExternalLinkage,
                            Constant::getNullValue(Int32Ty),
                            "__spirv_SubgroupMaxSize", nullptr,
                            GlobalValue::ThreadLocalMode::NotThreadLocal,
                            AddressSpace::ModuleScopePrivate);
  }
  return GV;
}

void lowerBlockReadCall(CallInst *CI, Module &M, Type *Int32Ty, Type *ElemTy,
                        Type *RetTy, unsigned NumRows,
                        Function *GetSubGroupLocalIdFn,
                        GlobalVariable *MaxSgSizeGV, DominatorTree &DT,
                        SmallPtrSetImpl<Instruction *> &DeadPtrCandidates) {
  LLVMContext &C = M.getContext();
  const DataLayout &DL = M.getDataLayout();
  tryLowerLoopPtrPhi(CI->getArgOperand(0), M, DT, DeadPtrCandidates);

  IRBuilder<> B(CI);
  Value *OrigPtr = CI->getArgOperand(0);
  unsigned IdxBits = DL.getIndexTypeSizeInBits(OrigPtr->getType());
  Type *IdxTy = IntegerType::get(C, IdxBits);
  int64_t ElemBytes =
      static_cast<int64_t>(ElemTy->getPrimitiveSizeInBits() / 8);

  SmallVector<Instruction *, 4> PeeledGEPs;
  auto [BasePtr, BaseElemOffset] =
      *peelConstantOffsetGEPs(OrigPtr, DL, IdxBits, ElemBytes,
                              /*FailOnUnaligned=*/false, PeeledGEPs);
  for (Instruction *G : PeeledGEPs) {
    DeadPtrCandidates.insert(G);
  }

  Value *SimdId = createSpirFuncCall(B, GetSubGroupLocalIdFn, {});
  Value *SimdIdIdx = B.CreateZExtOrTrunc(SimdId, IdxTy);
  Value *BaseIdx =
      BaseElemOffset.isZero()
          ? SimdIdIdx
          : B.CreateAdd(SimdIdIdx, ConstantInt::get(C, BaseElemOffset));

  Value *Res = nullptr;
  if (NumRows == 1) {
    Res = B.CreateLoad(ElemTy, clspv::CreateGEP(B, ElemTy, BasePtr, BaseIdx));
  } else {
    Value *MaxSgSize = B.CreateLoad(Int32Ty, MaxSgSizeGV);
    Value *MaxSgSizeIdx = B.CreateZExtOrTrunc(MaxSgSize, IdxTy);
    Res = PoisonValue::get(RetTy);
    for (unsigned r = 0; r < NumRows; ++r) {
      Value *Idx = BaseIdx;
      if (r != 0) {
        Value *RowOff =
            (r == 1) ? MaxSgSizeIdx
                     : B.CreateMul(MaxSgSizeIdx, ConstantInt::get(IdxTy, r));
        Idx = B.CreateAdd(BaseIdx, RowOff);
      }
      Value *Elem =
          B.CreateLoad(ElemTy, clspv::CreateGEP(B, ElemTy, BasePtr, Idx));
      Res = B.CreateInsertElement(Res, Elem, B.getInt32(r));
    }
  }
  CI->replaceAllUsesWith(Res);
  CI->eraseFromParent();
}

bool lowerIntelSubGroupBlockRead(Function &F) {
  if (F.use_empty() || F.arg_size() != 1 ||
      !F.getArg(0)->getType()->isPointerTy()) {
    return false;
  }
  SmallVector<CallInst *, 8> Calls;
  for (User *U : F.users()) {
    if (auto *CI = dyn_cast<CallInst>(U); CI && CI->getCalledFunction() == &F) {
      Calls.push_back(CI);
    }
  }
  if (Calls.empty()) {
    return false;
  }

  Module &M = *F.getParent();
  Type *Int32Ty = Type::getInt32Ty(M.getContext());
  Type *RetTy = F.getReturnType();
  Type *ElemTy = RetTy->getScalarType();
  unsigned NumRows = 1;
  if (auto *VTy = dyn_cast<FixedVectorType>(RetTy)) {
    NumRows = VTy->getNumElements();
  }

  Function *GetSubGroupLocalIdFn =
      getOrCreateSubGroupBuiltin(M, "_Z22get_sub_group_local_idv", Int32Ty, {});
  GlobalVariable *MaxSgSizeGV =
      (NumRows > 1) ? getOrCreateMaxSubgroupSizeGlobal(M, Int32Ty) : nullptr;

  DenseMap<Function *, std::unique_ptr<DominatorTree>> FuncDTMap;
  auto GetDomTree = [&](Function *Fn) -> DominatorTree & {
    auto &DT = FuncDTMap[Fn];
    if (!DT) {
      DT = std::make_unique<DominatorTree>(*Fn);
    }
    return *DT;
  };

  SmallPtrSet<Instruction *, 8> DeadPtrCandidates;
  for (CallInst *CI : Calls) {
    lowerBlockReadCall(CI, M, Int32Ty, ElemTy, RetTy, NumRows,
                       GetSubGroupLocalIdFn, MaxSgSizeGV,
                       GetDomTree(CI->getFunction()), DeadPtrCandidates);
  }
  eraseDeadInstructions(DeadPtrCandidates);
  return true;
}

// ============================================================================
// Matrix Multiply-Accumulate Lowering Helpers
// ============================================================================

bool emitMixedSignednessErrorStub(Function &F, Builtins::BuiltinType Builtin) {
  // Mixed-signedness int8 cooperative matrix configs are not supported;
  // replace with a side-effecting sentinel so SPIRVProducerPass always
  // reports a clean compilation error without tripping long-vector passes.
  SmallVector<CallInst *, 4> Calls;
  for (User *U : F.users()) {
    if (auto *CI = dyn_cast<CallInst>(U); CI && CI->getCalledFunction() == &F) {
      Calls.push_back(CI);
    }
  }
  if (Calls.empty()) {
    return false;
  }

  Module &M = *F.getParent();
  LLVMContext &C = M.getContext();
  const char *ErrIntrinsicName =
      (Builtin == Builtins::kIntelSubGroupI8U8MatrixMadK32)
          ? "clspv.coopmat_muladd_i8_u8"
          : "clspv.coopmat_muladd_u8_i8";
  Function *ErrFn = M.getFunction(ErrIntrinsicName);
  if (!ErrFn) {
    auto *FTy = FunctionType::get(Type::getVoidTy(C), {}, false);
    ErrFn = Function::Create(FTy, GlobalValue::ExternalLinkage,
                             ErrIntrinsicName, &M);
    ErrFn->setCallingConv(CallingConv::SPIR_FUNC);
  }
  for (CallInst *CI : Calls) {
    IRBuilder<> B(CI);
    B.CreateCall(ErrFn, {});
    CI->replaceAllUsesWith(Constant::getNullValue(CI->getType()));
    CI->eraseFromParent();
  }
  return true;
}

bool hasMatchingIncomingBlocks(PHINode *P0, PHINode *P1) {
  if (P0 == P1 || P0->getParent() != P1->getParent() ||
      P0->getNumIncomingValues() != P1->getNumIncomingValues()) {
    return false;
  }
  SmallPtrSet<BasicBlock *, 8> Seen0, Seen1;
  for (unsigned i = 0; i < P0->getNumIncomingValues(); ++i) {
    if (!Seen0.insert(P0->getIncomingBlock(i)).second ||
        !Seen1.insert(P1->getIncomingBlock(i)).second) {
      return false;
    }
  }
  for (unsigned i = 0; i < P0->getNumIncomingValues(); ++i) {
    if (!Seen1.count(P0->getIncomingBlock(i))) {
      return false;
    }
  }
  return true;
}

bool isPureSimdIdChainOp(Value *V) {
  if (auto *BO = dyn_cast<BinaryOperator>(V)) {
    switch (BO->getOpcode()) {
    case Instruction::Add:
    case Instruction::Sub:
    case Instruction::Mul:
    case Instruction::Shl:
    case Instruction::LShr:
    case Instruction::AShr:
    case Instruction::And:
    case Instruction::Or:
    case Instruction::Xor:
      return true;
    default:
      return false;
    }
  }
  if (auto *Cast = dyn_cast<CastInst>(V)) {
    switch (Cast->getOpcode()) {
    case Instruction::ZExt:
    case Instruction::SExt:
    case Instruction::Trunc:
    case Instruction::BitCast:
      return true;
    default:
      return false;
    }
  }
  return isa<GetElementPtrInst>(V) || isa<FreezeInst>(V);
}

struct PeeledIdx {
  Value *Base;
  int64_t ConstOff;
  bool ZeroExtend;
};

PeeledIdx peelIdxConst(Value *V, unsigned IdxBits) {
  bool ZExt = false;
  Value *Inner = V;
  if (auto *ZE = dyn_cast<ZExtInst>(V)) {
    Inner = ZE->getOperand(0);
    ZExt = true;
  } else if (auto *SE = dyn_cast<SExtInst>(V)) {
    Inner = SE->getOperand(0);
    ZExt = false;
  }

  auto FitsInInt64 = [&](const ConstantInt *CI) {
    return ZExt ? CI->getValue().getActiveBits() <= 63
                : CI->getValue().getSignificantBits() <= 64;
  };
  auto ExtractOff = [&](const ConstantInt *CI) -> int64_t {
    return ZExt ? static_cast<int64_t>(CI->getZExtValue()) : CI->getSExtValue();
  };

  if (auto *CI = dyn_cast<ConstantInt>(Inner)) {
    if (FitsInInt64(CI)) {
      return {nullptr, ExtractOff(CI), ZExt};
    }
    return {V, 0, false};
  }

  auto *BO = dyn_cast<BinaryOperator>(Inner);
  if (!BO) {
    if (Inner != V && isSimdIdCall(Inner)) {
      return {Inner, 0, ZExt};
    }
    return {V, 0, false};
  }

  Value *Other = nullptr;
  ConstantInt *CI = nullptr;
  if (auto *C1 = dyn_cast<ConstantInt>(BO->getOperand(1))) {
    Other = BO->getOperand(0);
    CI = C1;
  } else if (auto *C0 = dyn_cast<ConstantInt>(BO->getOperand(0))) {
    Other = BO->getOperand(1);
    CI = C0;
  }
  if (!CI || !FitsInInt64(CI)) {
    return {V, 0, false};
  }

  bool SafeThroughCast =
      (Inner == V) && (V->getType()->getIntegerBitWidth() >= IdxBits);
  if (BO->getOpcode() == Instruction::Add) {
    if (!SafeThroughCast) {
      SafeThroughCast = ZExt ? BO->hasNoUnsignedWrap() : BO->hasNoSignedWrap();
    }
    if (!SafeThroughCast && isSimdIdCall(Other) &&
        CI->getValue().getBitWidth() >= 5) {
      bool Overflow = false;
      APInt MaxLane(CI->getValue().getBitWidth(), 15);
      if (ZExt) {
        (void)CI->getValue().uadd_ov(MaxLane, Overflow);
      } else {
        (void)CI->getValue().sadd_ov(MaxLane, Overflow);
      }
      SafeThroughCast = !Overflow;
    }
    if (SafeThroughCast) {
      return {Other, ExtractOff(CI), ZExt};
    }
  } else if (BO->getOpcode() == Instruction::Or) {
    auto *PDI = dyn_cast<PossiblyDisjointInst>(BO);
    bool Disjoint = (PDI && PDI->isDisjoint()) ||
                    (isSimdIdCall(Other) && (CI->getZExtValue() & 15u) == 0);
    if (Disjoint && (SafeThroughCast || ZExt || !CI->getValue().isNegative())) {
      return {Other, ExtractOff(CI), ZExt};
    }
  }
  return {V, 0, false};
}

class MatrixMadLowerer {
public:
  MatrixMadLowerer(Function &F, Builtins::BuiltinType Builtin);
  bool run();

private:
  struct LaneShuffleInfo {
    Value *LaneId;
    Value *C0;
    Value *C1;
    Value *IsLoHalf;
    Value *EvenSrcLane;
    Value *OddSrcLane;
    Value *IsEvenCol;
  };

  struct CoopMatAccRef {
    Value *Mat;
    unsigned RowOffset;
  };

  struct MaterializedMat {
    Value *LoVec = nullptr;
    Value *HiVec = nullptr;
    Instruction *InsertAfter = nullptr;
  };

  struct HoistableLoopIdxInfo {
    BasicBlock *PreheaderBB;
    BasicBlock *LatchBB;
    Value *InitVal;
    BinaryOperator *StepBO;
    Value *StepVal;
    bool PhiOnLHS;
  };

  struct DirectLoadAnalysis {
    LoadInst *LI;
    Function *CallerFn;
    DenseMap<Value *, int> DepMap;
    DenseMap<PHINode *, HoistableLoopIdxInfo> HoistablePhis;
    LaneShuffleInfo Info;
  };

  struct DirectLoadGepPlan {
    SmallVector<GetElementPtrInst *, 4> GepChain;
    SmallVector<PeeledIdx, 4> PeeledIdxs;
    Value *GepBase = nullptr;
    bool AllInBounds = true;
    bool UseScalarI32Loads = false;
    bool UseFlattenedBaseGep = false;
    uint64_t FlatElemSize = 0;
    Type *FlatElemTy = nullptr;
    Type *IdxTy = nullptr;
    int PhiGepIdx = -1;
    int SimdGepIdx = -1;
    bool FoldSimdIntoPhi = false;
    uint64_t FoldedSimdScale = 0;
  };

  // Dominator / post-dominator caches.
  DominatorTree &getDomTree(Function *Fn);
  PostDominatorTree &getPostDomTree(Function *Fn);

  // Phase 1: Call discovery and short4 pairing.
  bool collectCallsAndCandidatePhis();
  void collectFunctionCallsAndPhis(Function &CallerFn);
  bool canPairShort4Calls(CallInst *First, size_t FirstIdx,
                          CallInst *Cand) const;
  void pairShort4MadCalls();

  // Phase 2: Candidate PHI filtering and reachability pruning.
  bool isValidCandidatePhi(PHINode *Phi) const;
  bool pruneUnreachablePromotablePhis();
  void filterAndPrunePromotablePhis();

  // Phase 3: Paired and unpaired short4 PHI validation.
  bool tryPairPhis(PHINode *P0, PHINode *P1);
  bool tryPairSameBlockUserPhis(Value *V0, Value *V1);
  void seedAndPropagatePairedPhis();
  void erasePairedPhi(PHINode *P0);
  bool hasOnlyPairedAccUses(
      PHINode *Phi, PHINode *ExpectedPartner,
      const DenseMap<CallInst *, CallInst *> &CallPartnerMap) const;
  bool isValidPairedPhi(PHINode *P0, PHINode *P1) const;
  bool pruneUnreachablePairedPhis();
  void validatePairedPhis();
  bool isUnpairedPromotablePhi(PHINode *P) const;
  bool isValidUnpairedPhi(PHINode *Phi) const;
  bool pruneUnreachableUnpairedPhis();
  void validateUnpairedPhis();
  void pairAndValidateShort4Phis();

  // Phase 4: Intrinsics and lane/word packing helpers.
  Function *getOrCreateCoopMatFn(const char *Name, Type *RetTy,
                                 ArrayRef<Type *> ParamTys,
                                 MemoryEffects MemEffects);
  void initBuiltins();
  Function *getLoadAFn();
  Function *getLoadBFn();
  Function *getLoadCFn();
  Function *getStoreFn();
  Function *getSubGroupShuffleVec4Fn();
  Function *getSubGroupShuffleI32Fn();
  LaneShuffleInfo getLaneInfo(Function *CallerFn);
  std::pair<Value *, Value *>
  shuffleVec4ToColPair(Value *PackedVec4, Function *CallerFn, IRBuilder<> &B);
  Value *combineLanePairToRowMajor16Words(Value *S0, Value *S1,
                                          Function *CallerFn, IRBuilder<> &B);
  Value *buildRowMajor16Words(Value *PackedVec4, Function *CallerFn,
                              IRBuilder<> &B);
  MaterializedMat untransposePacked32F16Acc(Value *LoVec, Value *HiVec,
                                            Function *CallerFn, IRBuilder<> &B);
  Value *emitLoadVec4sToMatC(Value *CLo, Value *CHi, Function *CallerFn,
                             IRBuilder<> &B);
  MaterializedMat emitStoreMat(Value *Mat, Function *CallerFn, IRBuilder<> &B);
  Value *getAccAsVec4(Value *Val, Function *CallerFn, IRBuilder<> &B);
  Value *getMatC(Value *Val, Function *CallerFn, IRBuilder<> &B);
  Value *getPairedMatC(Value *ValLo, Value *ValHi, Function *CallerFn,
                       IRBuilder<> &B);
  Value *emitValFromStoreRes(const MaterializedMat &MatRes, unsigned RowOffset,
                             IRBuilder<> &B);
  Value *packASlice(Value *A, IRBuilder<> &B);
  Value *emitScalarShuffle(Value *Val, Value *Lane, IRBuilder<> &SB);

  // Phase 5: Direct Matrix A load folding and block-read fusion.
  bool isOnlyUsedAsMadA(CallInst *BR) const;
  bool matchHoistableLoopIdxPhi(PHINode *P, DirectLoadAnalysis &Analysis,
                                DominatorTree &DT, PostDominatorTree &PDT);
  int classifySimdIdPtrExpr(Value *V, DirectLoadAnalysis &Analysis,
                            DominatorTree &DT, PostDominatorTree &PDT,
                            unsigned &Nodes, bool &SawSimdId);
  PHINode *getOrCreateHoistedLoopPhi(PHINode *P, uint64_t SimdScale, bool IsC1,
                                     const DirectLoadAnalysis &Analysis);
  Value *cloneSimdIdExprForLane(Value *V, Value *LaneVal, bool IsC1,
                                const DirectLoadAnalysis &Analysis,
                                IRBuilder<> &LB,
                                DenseMap<Value *, Value *> &CloneMap);
  DirectLoadGepPlan
  analyzeDirectLoadGepChain(Value *Ptr, const DirectLoadAnalysis &Analysis);
  void planFlattenedGepFolding(const DirectLoadAnalysis &Analysis,
                               DirectLoadGepPlan &Plan);
  Value *padLoadedWordsToVec4(Value *Loaded, IRBuilder<> &LB);
  void recordPeeledIdxDeadCandidates(Value *OrigIdx, Value *PeeledBase);
  std::pair<Value *, int64_t>
  buildFlattenedLaneIdx(const DirectLoadAnalysis &Analysis,
                        const DirectLoadGepPlan &Plan, Value *LaneVal,
                        bool IsC1, IRBuilder<> &LB);
  Value *buildOffsetIndex(Value *DynIdx, int64_t ConstOff, Type *IdxTy,
                          IRBuilder<> &LB);
  Value *emitScalarI32LaneLoad(const DirectLoadAnalysis &Analysis,
                               const DirectLoadGepPlan &Plan, Value *LaneVal,
                               bool IsC1, Align ScalarAlign, IRBuilder<> &LB);
  Value *emitFlattenedVectorLaneLoad(const DirectLoadAnalysis &Analysis,
                                     const DirectLoadGepPlan &Plan,
                                     Value *LaneVal, bool IsC1, Type *LoadVecTy,
                                     IRBuilder<> &LB);
  std::pair<Value *, Value *>
  emitFlattenedDirectLaneLoads(const DirectLoadAnalysis &Analysis,
                               const DirectLoadGepPlan &Plan, IRBuilder<> &LB);
  std::pair<Value *, Value *> tryLoadDirectLanePair(Value *AVal,
                                                    CallInst *AnchorCI);
  Value *tryFuseBlockReadToPacked32Words(Value *AVal);
  Value *buildMatAWordsUnfused(Value *AVal, CallInst *AnchorCI, IRBuilder<> &B);
  Value *buildPairedMatAWords(Value *A0, Value *A1, CallInst *AnchorCI,
                              IRBuilder<> &B);
  Value *getMatA(Value *AVal, CallInst *AnchorCI, IRBuilder<> &B);
  Value *getPairedMatA(Value *A0, Value *A1, CallInst *AnchorCI,
                       IRBuilder<> &B);
  Value *getMatB(Value *BVal, CallInst *AnchorCI, IRBuilder<> &B);

  // Phase 6: IR rewriting and cleanup.
  void createPromotedMatPhis();
  void lowerMadCalls();
  void populatePromotedMatPhis();
  BasicBlock *findUniformMaterializationBlock(Instruction *Anchor,
                                              BasicBlock *EmitBB);
  void replaceExternalUses(Instruction *V);
  void replaceAllExternalUses();
  void cleanupDeadInstructions();

  Function &TargetFn;
  Builtins::BuiltinType Builtin;
  Module &M;
  LLVMContext &C;
  Type *Int8Ty;
  Type *Int32Ty;
  Type *FloatTy;
  Type *HalfTy;
  FixedVectorType *Vec2Int16Ty;
  FixedVectorType *Vec2Int32Ty;
  FixedVectorType *Vec4Int32Ty;
  Type *CallRetTy;
  bool IsHalfRet;
  bool IsFloat;
  bool UseF16Acc;
  bool UsePacked32Layout;
  bool ConvertHalfAcc;
  Type *ElemABTy;
  uint32_t KDim;
  Type *ElemCTy;
  FixedVectorType *Vec4AccTy;
  StructType *StoreRetTy;
  MemoryEffects CoopMatStageMemEffects;
  unsigned NumRows;
  unsigned NumADwords;
  Type *MatATy;
  Type *MatBTy;
  Type *MatCTy;

  Function *CoopMatFn = nullptr;
  Function *GetSubGroupLocalIdFn = nullptr;

  SmallPtrSet<Function *, 4> CallerFns;
  DenseSet<CallInst *> MadCallSet;
  SmallVector<CallInst *, 8> MadCalls;
  DenseMap<CallInst *, size_t> MadCallIndex;
  DenseSet<PHINode *> PromotablePhis;
  SmallVector<PHINode *, 8> PromotablePhiOrder;
  DenseMap<CallInst *, CallInst *> PairSecond;
  DenseMap<CallInst *, CallInst *> PairFirst;
  DenseMap<PHINode *, PHINode *> PairedPhiSecond;
  DenseMap<PHINode *, PHINode *> PairedPhiFirst;
  SmallVector<PHINode *, 8> PairedPhiLoOrder;

  DenseMap<Function *, std::unique_ptr<DominatorTree>> FuncDTMap;
  DenseMap<Function *, std::unique_ptr<PostDominatorTree>> FuncPDTMap;
  DenseMap<Function *, LaneShuffleInfo> FuncLaneMap;
  DenseMap<Value *, CoopMatAccRef> AccMatMap;

  DenseMap<CallInst *, Value *> FusedBlockReadCache;
  DenseMap<LoadInst *, std::pair<Value *, Value *>> DirectLaneLoadCache;
  DenseMap<std::pair<PHINode *, uint64_t>, std::pair<PHINode *, PHINode *>>
      HoistedLoopIdxPhiCache;
  SmallVector<CallInst *, 8> DeadBlockReadCandidates;
  SmallVector<LoadInst *, 8> DeadLoadCandidates;
  SmallPtrSet<Instruction *, 8> DeadPtrCandidates;

  DenseMap<std::pair<Value *, BasicBlock *>, CallInst *> MatACache;
  DenseMap<std::tuple<Value *, Value *, BasicBlock *>, CallInst *>
      PairedMatACache;
  DenseMap<std::pair<Value *, BasicBlock *>, CallInst *> MatBCache;
  DenseMap<std::pair<Value *, BasicBlock *>, MaterializedMat> StoreMatCache;
};

MatrixMadLowerer::MatrixMadLowerer(Function &F, Builtins::BuiltinType Builtin)
    : TargetFn(F), Builtin(Builtin), M(*F.getParent()), C(M.getContext()),
      Int8Ty(Type::getInt8Ty(C)), Int32Ty(Type::getInt32Ty(C)),
      FloatTy(Type::getFloatTy(C)), HalfTy(Type::getHalfTy(C)),
      Vec2Int16Ty(FixedVectorType::get(Type::getInt16Ty(C), 2)),
      Vec2Int32Ty(FixedVectorType::get(Int32Ty, 2)),
      Vec4Int32Ty(FixedVectorType::get(Int32Ty, 4)),
      CallRetTy(F.getReturnType()),
      IsHalfRet(CallRetTy->getScalarType()->isHalfTy()),
      IsFloat(Builtin == Builtins::kIntelSubGroupF16F16MatrixMadK16),
      UseF16Acc(IsFloat && IsHalfRet && clspv::Option::CoopMatF16Acc()),
      UsePacked32Layout(clspv::Option::CoopMatLayout() ==
                        clspv::Option::CoopMatLayoutMode::Packed32RowACColB),
      ConvertHalfAcc(IsHalfRet && !UseF16Acc),
      ElemABTy(IsFloat ? HalfTy : Int8Ty), KDim(IsFloat ? 16 : 32),
      ElemCTy(UseF16Acc ? HalfTy : (IsFloat ? FloatTy : Int32Ty)),
      Vec4AccTy(FixedVectorType::get(ElemCTy, 4)),
      StoreRetTy(StructType::get(C, {Vec4AccTy, Vec4AccTy})),
      CoopMatStageMemEffects(UsePacked32Layout
                                 ? MemoryEffects::none()
                                 : MemoryEffects::inaccessibleMemOnly()) {
  NumRows = 1;
  if (auto *VTy = dyn_cast<FixedVectorType>(CallRetTy)) {
    NumRows = VTy->getNumElements();
  }
  NumADwords = (NumRows + 1) / 2;
  MatATy =
      clspv::GetCooperativeMatrixType(ElemABTy, spv::ScopeSubgroup, 8, KDim,
                                      spv::CooperativeMatrixUseMatrixAKHR);
  MatBTy =
      clspv::GetCooperativeMatrixType(ElemABTy, spv::ScopeSubgroup, KDim, 16,
                                      spv::CooperativeMatrixUseMatrixBKHR);
  MatCTy = clspv::GetCooperativeMatrixType(
      ElemCTy, spv::ScopeSubgroup, 8, 16,
      spv::CooperativeMatrixUseMatrixAccumulatorKHR);
}

bool MatrixMadLowerer::run() {
  if (!collectCallsAndCandidatePhis()) {
    return false;
  }
  pairShort4MadCalls();
  filterAndPrunePromotablePhis();
  if (NumRows == 4 && !PairSecond.empty()) {
    pairAndValidateShort4Phis();
  }
  initBuiltins();
  createPromotedMatPhis();
  lowerMadCalls();
  populatePromotedMatPhis();
  replaceAllExternalUses();
  cleanupDeadInstructions();
  return true;
}

DominatorTree &MatrixMadLowerer::getDomTree(Function *Fn) {
  auto &DT = FuncDTMap[Fn];
  if (!DT) {
    DT = std::make_unique<DominatorTree>(*Fn);
  }
  return *DT;
}

PostDominatorTree &MatrixMadLowerer::getPostDomTree(Function *Fn) {
  auto &PDT = FuncPDTMap[Fn];
  if (!PDT) {
    PDT = std::make_unique<PostDominatorTree>(*Fn);
  }
  return *PDT;
}

void MatrixMadLowerer::collectFunctionCallsAndPhis(Function &CallerFn) {
  for (BasicBlock &BB : CallerFn) {
    for (Instruction &I : BB) {
      if (auto *Phi = dyn_cast<PHINode>(&I);
          Phi && Phi->getType() == CallRetTy &&
          PromotablePhis.insert(Phi).second) {
        PromotablePhiOrder.push_back(Phi);
      } else if (auto *CI = dyn_cast<CallInst>(&I);
                 CI && MadCallSet.count(CI)) {
        MadCallIndex[CI] = MadCalls.size();
        MadCalls.push_back(CI);
      }
    }
  }
}

bool MatrixMadLowerer::collectCallsAndCandidatePhis() {
  for (User *U : TargetFn.users()) {
    if (auto *CI = dyn_cast<CallInst>(U);
        CI && CI->getCalledFunction() == &TargetFn) {
      MadCallSet.insert(CI);
      CallerFns.insert(CI->getFunction());
    }
  }
  if (MadCallSet.empty()) {
    return false;
  }
  for (Function &CallerFn : M) {
    if (CallerFns.count(&CallerFn)) {
      collectFunctionCallsAndPhis(CallerFn);
    }
  }
  return true;
}

bool MatrixMadLowerer::canPairShort4Calls(CallInst *First, size_t FirstIdx,
                                          CallInst *Cand) const {
  if (PairFirst.count(Cand) ||
      First->getArgOperand(1) != Cand->getArgOperand(1) ||
      Cand->getArgOperand(2) == First) {
    return false;
  }
  if (auto *CandAccCI = dyn_cast<CallInst>(Cand->getArgOperand(2));
      CandAccCI && MadCallIndex.count(CandAccCI)) {
    CallInst *EmitCI =
        PairFirst.count(CandAccCI) ? PairFirst.lookup(CandAccCI) : CandAccCI;
    if (MadCallIndex.lookup(EmitCI) >= FirstIdx) {
      return false;
    }
  }
  for (User *U : First->users()) {
    auto *UI = dyn_cast<Instruction>(U);
    if (!UI || isa<PHINode>(UI) || UI->getParent() != First->getParent()) {
      continue;
    }
    if (!Cand->comesBefore(UI)) {
      return false;
    }
  }
  return true;
}

// Pair 4-row (short4) calls sharing Matrix B within the same basic block
// before deciding PHI promotion so paired and unpaired PHIs can be promoted
// soundly to cooperative matrix PHIs.
void MatrixMadLowerer::pairShort4MadCalls() {
  if (NumRows != 4) {
    return;
  }
  for (size_t idx = 0; idx < MadCalls.size(); ++idx) {
    CallInst *CI = MadCalls[idx];
    if (PairFirst.count(CI)) {
      continue;
    }
    for (size_t j = idx + 1; j < MadCalls.size(); ++j) {
      CallInst *Cand = MadCalls[j];
      if (Cand->getParent() != CI->getParent()) {
        break;
      }
      if (canPairShort4Calls(CI, idx, Cand)) {
        PairSecond[CI] = Cand;
        PairFirst[Cand] = CI;
        break;
      }
    }
  }
}

bool MatrixMadLowerer::isValidCandidatePhi(PHINode *Phi) const {
  bool HasMadOrPhiIncoming = false;
  for (unsigned i = 0; i < Phi->getNumIncomingValues(); ++i) {
    Value *InVal = Phi->getIncomingValue(i);
    if (auto *InCI = dyn_cast<CallInst>(InVal);
        InCI && MadCallSet.count(InCI)) {
      HasMadOrPhiIncoming = true;
    } else if (auto *InPhi = dyn_cast<PHINode>(InVal);
               InPhi && PromotablePhis.count(InPhi)) {
      HasMadOrPhiIncoming = true;
    } else if (!isa<Constant>(InVal)) {
      return false;
    }
  }
  return HasMadOrPhiIncoming;
}

bool MatrixMadLowerer::pruneUnreachablePromotablePhis() {
  SmallVector<PHINode *, 8> ForwardSeeds;
  SmallVector<PHINode *, 8> BackwardSeeds;
  for (CallInst *CI : MadCalls) {
    for (User *U : CI->users()) {
      if (auto *P = dyn_cast<PHINode>(U); P && PromotablePhis.count(P)) {
        ForwardSeeds.push_back(P);
      }
    }
    if (auto *P = dyn_cast<PHINode>(CI->getArgOperand(2))) {
      BackwardSeeds.push_back(P);
    }
  }
  return pruneUnreachablePhis(
      PromotablePhiOrder,
      [&](PHINode *P) { return PromotablePhis.count(P) != 0; }, ForwardSeeds,
      BackwardSeeds, [&](PHINode *P) { PromotablePhis.erase(P); });
}

void MatrixMadLowerer::filterAndPrunePromotablePhis() {
  // Cooperative matrix OpPhi nodes (and any incoming staging loads) require
  // subgroup-uniform control flow.
  for (PHINode *Phi : PromotablePhiOrder) {
    if (!PromotablePhis.count(Phi)) {
      continue;
    }
    Function *CallerFn = Phi->getFunction();
    DominatorTree &DT = getDomTree(CallerFn);
    PostDominatorTree &PDT = getPostDomTree(CallerFn);
    if (!checkPhiControlFlowUniform(Phi, DT, PDT, [&](Value *Cond) {
          return isSubgroupUniform(Cond, CallerFn, DT, PDT, UsePacked32Layout);
        })) {
      PromotablePhis.erase(Phi);
    }
  }

  bool Changed = true;
  while (Changed) {
    Changed = false;
    SmallVector<PHINode *, 8> ToRemovePhis;
    for (PHINode *Phi : PromotablePhiOrder) {
      if (PromotablePhis.count(Phi) && !isValidCandidatePhi(Phi)) {
        ToRemovePhis.push_back(Phi);
      }
    }
    if (!ToRemovePhis.empty()) {
      for (PHINode *Phi : ToRemovePhis) {
        PromotablePhis.erase(Phi);
      }
      Changed = true;
    }
    if (pruneUnreachablePromotablePhis()) {
      Changed = true;
    }
  }
}

bool MatrixMadLowerer::tryPairPhis(PHINode *P0, PHINode *P1) {
  if (!P0 || !P1 || !PromotablePhis.count(P0) || !PromotablePhis.count(P1) ||
      PairedPhiSecond.count(P0) || PairedPhiFirst.count(P0) ||
      PairedPhiSecond.count(P1) || PairedPhiFirst.count(P1) ||
      !hasMatchingIncomingBlocks(P0, P1)) {
    return false;
  }
  PairedPhiSecond[P0] = P1;
  PairedPhiFirst[P1] = P0;
  PairedPhiLoOrder.push_back(P0);
  return true;
}

bool MatrixMadLowerer::tryPairSameBlockUserPhis(Value *V0, Value *V1) {
  bool Added = false;
  for (User *U0 : V0->users()) {
    auto *P0 = dyn_cast<PHINode>(U0);
    if (!P0 || !PromotablePhis.count(P0)) {
      continue;
    }
    for (User *U1 : V1->users()) {
      if (auto *P1 = dyn_cast<PHINode>(U1);
          P1 && PromotablePhis.count(P1) &&
          P0->getParent() == P1->getParent()) {
        Added |= tryPairPhis(P0, P1);
      }
    }
  }
  return Added;
}

void MatrixMadLowerer::seedAndPropagatePairedPhis() {
  for (CallInst *CI : MadCalls) {
    CallInst *NextCI = PairSecond.lookup(CI);
    if (!NextCI) {
      continue;
    }
    tryPairPhis(dyn_cast<PHINode>(CI->getArgOperand(2)),
                dyn_cast<PHINode>(NextCI->getArgOperand(2)));
    tryPairSameBlockUserPhis(CI, NextCI);
  }

  // Propagate PHI pairs forward to downstream PHIs in deterministic order.
  bool Propagated = true;
  while (Propagated) {
    Propagated = false;
    for (size_t i = 0; i < PairedPhiLoOrder.size(); ++i) {
      PHINode *P0 = PairedPhiLoOrder[i];
      PHINode *P1 = PairedPhiSecond[P0];
      Propagated |= tryPairSameBlockUserPhis(P0, P1);
    }
  }
}

void MatrixMadLowerer::erasePairedPhi(PHINode *P0) {
  PHINode *P1 = PairedPhiSecond[P0];
  PairedPhiSecond.erase(P0);
  PairedPhiFirst.erase(P1);
}

bool MatrixMadLowerer::hasOnlyPairedAccUses(
    PHINode *Phi, PHINode *ExpectedPartner,
    const DenseMap<CallInst *, CallInst *> &CallPartnerMap) const {
  for (Use &U : Phi->uses()) {
    auto *UCI = dyn_cast<CallInst>(U.getUser());
    if (!UCI || !MadCallSet.count(UCI) || U.getOperandNo() != 2) {
      continue;
    }
    CallInst *Partner = CallPartnerMap.lookup(UCI);
    if (!Partner || Partner->getArgOperand(2) != ExpectedPartner) {
      return false;
    }
  }
  return true;
}

bool MatrixMadLowerer::isValidPairedPhi(PHINode *P0, PHINode *P1) const {
  for (unsigned i = 0; i < P0->getNumIncomingValues(); ++i) {
    BasicBlock *InBB = P0->getIncomingBlock(i);
    Value *In0 = P0->getIncomingValue(i);
    Value *In1 = P1->getIncomingValueForBlock(InBB);
    if (isa<Constant>(In0) && isa<Constant>(In1)) {
      continue;
    }
    if (auto *C0 = dyn_cast<CallInst>(In0);
        C0 && PairSecond.lookup(C0) == In1) {
      continue;
    }
    if (auto *Q0 = dyn_cast<PHINode>(In0);
        Q0 && PairedPhiSecond.lookup(Q0) == In1) {
      continue;
    }
    return false;
  }
  return hasOnlyPairedAccUses(P0, P1, PairSecond) &&
         hasOnlyPairedAccUses(P1, P0, PairFirst);
}

bool MatrixMadLowerer::pruneUnreachablePairedPhis() {
  SmallVector<PHINode *, 8> ForwardSeeds;
  for (PHINode *P0 : PairedPhiLoOrder) {
    PHINode *P1 = PairedPhiSecond.lookup(P0);
    if (!P1) {
      continue;
    }
    for (unsigned i = 0; i < P0->getNumIncomingValues(); ++i) {
      BasicBlock *InBB = P0->getIncomingBlock(i);
      if (auto *C0 = dyn_cast<CallInst>(P0->getIncomingValue(i));
          C0 && PairSecond.lookup(C0) == P1->getIncomingValueForBlock(InBB)) {
        ForwardSeeds.push_back(P0);
        break;
      }
    }
  }

  SmallVector<PHINode *, 8> BackwardSeeds;
  for (CallInst *CI : MadCalls) {
    CallInst *NextCI = PairSecond.lookup(CI);
    if (!NextCI) {
      continue;
    }
    if (auto *P0 = dyn_cast<PHINode>(CI->getArgOperand(2));
        P0 && PairedPhiSecond.lookup(P0) == NextCI->getArgOperand(2)) {
      BackwardSeeds.push_back(P0);
    }
  }

  return pruneUnreachablePhis(
      PairedPhiLoOrder,
      [&](PHINode *P) { return PairedPhiSecond.count(P) != 0; }, ForwardSeeds,
      BackwardSeeds, [&](PHINode *P) { erasePairedPhi(P); });
}

void MatrixMadLowerer::validatePairedPhis() {
  bool Changed = true;
  while (Changed) {
    Changed = false;
    SmallVector<PHINode *, 8> BadLoPhis;
    for (PHINode *P0 : PairedPhiLoOrder) {
      PHINode *P1 = PairedPhiSecond.lookup(P0);
      if (P1 && !isValidPairedPhi(P0, P1)) {
        BadLoPhis.push_back(P0);
      }
    }
    if (!BadLoPhis.empty()) {
      for (PHINode *P0 : BadLoPhis) {
        erasePairedPhi(P0);
      }
      Changed = true;
      continue;
    }
    if (pruneUnreachablePairedPhis()) {
      Changed = true;
    }
  }
}

bool MatrixMadLowerer::isUnpairedPromotablePhi(PHINode *P) const {
  return PromotablePhis.count(P) && !PairedPhiSecond.count(P) &&
         !PairedPhiFirst.count(P);
}

bool MatrixMadLowerer::isValidUnpairedPhi(PHINode *Phi) const {
  bool HasUnpairedSrc = false;
  for (unsigned i = 0; i < Phi->getNumIncomingValues(); ++i) {
    Value *InVal = Phi->getIncomingValue(i);
    if (isa<Constant>(InVal)) {
      continue;
    }
    if (auto *InCI = dyn_cast<CallInst>(InVal);
        InCI && MadCallSet.count(InCI) && !PairSecond.count(InCI) &&
        !PairFirst.count(InCI)) {
      HasUnpairedSrc = true;
      continue;
    }
    if (auto *InPhi = dyn_cast<PHINode>(InVal);
        InPhi && isUnpairedPromotablePhi(InPhi)) {
      HasUnpairedSrc = true;
      continue;
    }
    return false;
  }
  if (!HasUnpairedSrc) {
    return false;
  }
  for (Use &U : Phi->uses()) {
    if (auto *UCI = dyn_cast<CallInst>(U.getUser());
        UCI && MadCallSet.count(UCI) && U.getOperandNo() == 2 &&
        (PairSecond.count(UCI) || PairFirst.count(UCI))) {
      return false;
    }
  }
  return true;
}

bool MatrixMadLowerer::pruneUnreachableUnpairedPhis() {
  SmallVector<PHINode *, 8> ForwardSeeds;
  SmallVector<PHINode *, 8> BackwardSeeds;
  for (CallInst *CI : MadCalls) {
    if (PairSecond.count(CI) || PairFirst.count(CI)) {
      continue;
    }
    for (User *U : CI->users()) {
      if (auto *P = dyn_cast<PHINode>(U); P && isUnpairedPromotablePhi(P)) {
        ForwardSeeds.push_back(P);
      }
    }
    if (auto *P = dyn_cast<PHINode>(CI->getArgOperand(2))) {
      BackwardSeeds.push_back(P);
    }
  }
  return pruneUnreachablePhis(
      PromotablePhiOrder,
      [&](PHINode *P) { return isUnpairedPromotablePhi(P); }, ForwardSeeds,
      BackwardSeeds, [&](PHINode *P) { PromotablePhis.erase(P); });
}

// Any remaining unpaired candidate PHI can only be promoted if it neither
// receives from nor feeds any paired call or paired PHI, and remains
// reachable from and reaching unpaired matrix_mad calls.
void MatrixMadLowerer::validateUnpairedPhis() {
  bool Changed = true;
  while (Changed) {
    Changed = false;
    SmallVector<PHINode *, 8> ToRemovePhis;
    for (PHINode *Phi : PromotablePhiOrder) {
      if (isUnpairedPromotablePhi(Phi) && !isValidUnpairedPhi(Phi)) {
        ToRemovePhis.push_back(Phi);
      }
    }
    if (!ToRemovePhis.empty()) {
      for (PHINode *Phi : ToRemovePhis) {
        PromotablePhis.erase(Phi);
      }
      Changed = true;
      continue;
    }
    if (pruneUnreachableUnpairedPhis()) {
      Changed = true;
    }
  }
}

// For paired short4 calls, pair matching accumulator PHIs into a single
// shared cooperative matrix PHI and reject single-half PHIs that participate
// in a paired call (to prevent corrupting the upper 4 rows).
void MatrixMadLowerer::pairAndValidateShort4Phis() {
  seedAndPropagatePairedPhis();
  validatePairedPhis();
  validateUnpairedPhis();
}

Function *MatrixMadLowerer::getOrCreateCoopMatFn(const char *Name, Type *RetTy,
                                                 ArrayRef<Type *> ParamTys,
                                                 MemoryEffects MemEffects) {
  Function *Fn = M.getFunction(Name);
  if (!Fn) {
    auto *FTy = FunctionType::get(RetTy, ParamTys, false);
    Fn = Function::Create(FTy, GlobalValue::ExternalLinkage, Name, &M);
    Fn->setCallingConv(CallingConv::SPIR_FUNC);
    Fn->setMemoryEffects(MemEffects);
    Fn->addFnAttr(Attribute::NoUnwind);
    Fn->addFnAttr(Attribute::WillReturn);
    Fn->addFnAttr(Attribute::Convergent);
  }
  return Fn;
}

void MatrixMadLowerer::initBuiltins() {
  const char *MulAddName = nullptr;
  switch (Builtin) {
  case Builtins::kIntelSubGroupF16F16MatrixMadK16:
    MulAddName = UseF16Acc ? "clspv.coopmat_muladd_f16_acc_f16"
                           : "clspv.coopmat_muladd_f16";
    break;
  case Builtins::kIntelSubGroupI8I8MatrixMadK32:
    MulAddName = "clspv.coopmat_muladd_i8";
    break;
  case Builtins::kIntelSubGroupU8U8MatrixMadK32:
    MulAddName = "clspv.coopmat_muladd_u8";
    break;
  default:
    llvm_unreachable("Unexpected matrix mad builtin");
  }
  CoopMatFn = getOrCreateCoopMatFn(MulAddName, MatCTy, {MatATy, MatBTy, MatCTy},
                                   MemoryEffects::none());
  GetSubGroupLocalIdFn =
      getOrCreateSubGroupBuiltin(M, "_Z22get_sub_group_local_idv", Int32Ty, {});
}

Function *MatrixMadLowerer::getLoadAFn() {
  return getOrCreateCoopMatFn(IsFloat ? "clspv.coopmat_load_a_f16"
                                      : "clspv.coopmat_load_a_i8",
                              MatATy, {Vec4Int32Ty}, CoopMatStageMemEffects);
}

Function *MatrixMadLowerer::getLoadBFn() {
  return getOrCreateCoopMatFn(
      IsFloat ? "clspv.coopmat_load_b_f16" : "clspv.coopmat_load_b_i8", MatBTy,
      {Vec4Int32Ty, Vec4Int32Ty}, CoopMatStageMemEffects);
}

Function *MatrixMadLowerer::getLoadCFn() {
  if (UseF16Acc) {
    return getOrCreateCoopMatFn("clspv.coopmat_load_c_f16", MatCTy,
                                {Vec4Int32Ty}, CoopMatStageMemEffects);
  }
  return getOrCreateCoopMatFn(
      IsFloat ? "clspv.coopmat_load_c_f32" : "clspv.coopmat_load_c_i32", MatCTy,
      {Vec4AccTy, Vec4AccTy}, CoopMatStageMemEffects);
}

Function *MatrixMadLowerer::getStoreFn() {
  const char *Name = UseF16Acc ? "clspv.coopmat_store_f16"
                               : (IsFloat ? "clspv.coopmat_store_f32"
                                          : "clspv.coopmat_store_i32");
  return getOrCreateCoopMatFn(Name, StoreRetTy, {MatCTy},
                              CoopMatStageMemEffects);
}

Function *MatrixMadLowerer::getSubGroupShuffleVec4Fn() {
  return getOrCreateSubGroupBuiltin(M, "_Z17sub_group_shuffleDv4_jj",
                                    Vec4Int32Ty, {Vec4Int32Ty, Int32Ty});
}

Function *MatrixMadLowerer::getSubGroupShuffleI32Fn() {
  return getOrCreateSubGroupBuiltin(M, "_Z17sub_group_shufflejj", Int32Ty,
                                    {Int32Ty, Int32Ty});
}

MatrixMadLowerer::LaneShuffleInfo
MatrixMadLowerer::getLaneInfo(Function *CallerFn) {
  if (auto It = FuncLaneMap.find(CallerFn); It != FuncLaneMap.end()) {
    return It->second;
  }
  BasicBlock &EntryBB = CallerFn->getEntryBlock();
  auto InsertIt = EntryBB.getFirstInsertionPt();
  while (InsertIt != EntryBB.end() && isa<AllocaInst>(&*InsertIt)) {
    ++InsertIt;
  }
  IRBuilder<> EntryB(&*InsertIt);
  Value *LaneId = createSpirFuncCall(EntryB, GetSubGroupLocalIdFn, {});
  Value *ColDword = EntryB.CreateAnd(LaneId, EntryB.getInt32(7));
  Value *C0 = EntryB.CreateShl(ColDword, EntryB.getInt32(1));
  Value *C1 = EntryB.CreateOr(C0, EntryB.getInt32(1));
  Value *IsLoHalf = EntryB.CreateICmpULT(LaneId, EntryB.getInt32(8));
  Value *EvenSrcLane = nullptr;
  Value *OddSrcLane = nullptr;
  Value *IsEvenCol = nullptr;
  if (UseF16Acc && UsePacked32Layout) {
    EvenSrcLane = EntryB.CreateLShr(LaneId, EntryB.getInt32(1));
    OddSrcLane = EntryB.CreateOr(EvenSrcLane, EntryB.getInt32(8));
    Value *ColBit = EntryB.CreateAnd(LaneId, EntryB.getInt32(1));
    IsEvenCol = EntryB.CreateICmpEQ(ColBit, EntryB.getInt32(0));
  }
  LaneShuffleInfo Info{LaneId,      C0,         C1,       IsLoHalf,
                       EvenSrcLane, OddSrcLane, IsEvenCol};
  FuncLaneMap[CallerFn] = Info;
  return Info;
}

std::pair<Value *, Value *>
MatrixMadLowerer::shuffleVec4ToColPair(Value *PackedVec4, Function *CallerFn,
                                       IRBuilder<> &B) {
  LaneShuffleInfo Info = getLaneInfo(CallerFn);
  Function *ShufFn = getSubGroupShuffleVec4Fn();
  Value *S0 = createSpirFuncCall(B, ShufFn, {PackedVec4, Info.C0});
  Value *S1 = createSpirFuncCall(B, ShufFn, {PackedVec4, Info.C1});
  return {S0, S1};
}

// Combine column-pair dwords (S0 from lane C0, S1 from lane C1) into 4
// row-major 32-bit words per lane:
// - Portable: lanes 0..7 get rows 0..3; lanes 8..15 get rows 4..7.
// - Packed32RowACColB: lanes 0..7 get even rows 0,2,4,6; lanes 8..15 get odd
//   rows 1,3,5,7 (matching 32-bit dword-packed striped row-major layout).
Value *MatrixMadLowerer::combineLanePairToRowMajor16Words(Value *S0, Value *S1,
                                                          Function *CallerFn,
                                                          IRBuilder<> &B) {
  LaneShuffleInfo Info = getLaneInfo(CallerFn);
  Value *Words = PoisonValue::get(Vec4Int32Ty);
  if (UsePacked32Layout) {
    for (unsigned i = 0; i < 4; ++i) {
      Value *P0 = B.CreateExtractElement(S0, B.getInt32(i));
      Value *P1 = B.CreateExtractElement(S1, B.getInt32(i));
      Value *EvenW = B.CreateOr(B.CreateAnd(P0, B.getInt32(0xFFFFu)),
                                B.CreateShl(P1, B.getInt32(16)));
      Value *OddW = B.CreateOr(B.CreateLShr(P0, B.getInt32(16)),
                               B.CreateAnd(P1, B.getInt32(0xFFFF0000u)));
      Value *W = B.CreateSelect(Info.IsLoHalf, EvenW, OddW);
      Words = B.CreateInsertElement(Words, W, B.getInt32(i));
    }
    return Words;
  }
  for (unsigned Pair = 0; Pair < 2; ++Pair) {
    Value *S0Lo = B.CreateExtractElement(S0, B.getInt32(Pair));
    Value *S0Hi = B.CreateExtractElement(S0, B.getInt32(Pair + 2));
    Value *S1Lo = B.CreateExtractElement(S1, B.getInt32(Pair));
    Value *S1Hi = B.CreateExtractElement(S1, B.getInt32(Pair + 2));
    Value *P0 = B.CreateSelect(Info.IsLoHalf, S0Lo, S0Hi);
    Value *P1 = B.CreateSelect(Info.IsLoHalf, S1Lo, S1Hi);
    Value *W0 = B.CreateOr(B.CreateAnd(P0, B.getInt32(0xFFFFu)),
                           B.CreateShl(P1, B.getInt32(16)));
    Value *W1 = B.CreateOr(B.CreateLShr(P0, B.getInt32(16)),
                           B.CreateAnd(P1, B.getInt32(0xFFFF0000u)));
    Words = B.CreateInsertElement(Words, W0, B.getInt32(Pair * 2));
    Words = B.CreateInsertElement(Words, W1, B.getInt32(Pair * 2 + 1));
  }
  return Words;
}

// Transpose a per-lane 8x16-bit column (packed as <4 x i32>) across the
// 16-lane subgroup into 4 ready-to-store row-major 32-bit words per lane.
Value *MatrixMadLowerer::buildRowMajor16Words(Value *PackedVec4,
                                              Function *CallerFn,
                                              IRBuilder<> &B) {
  auto [S0, S1] = shuffleVec4ToColPair(PackedVec4, CallerFn, B);
  return combineLanePairToRowMajor16Words(S0, S1, CallerFn, B);
}

// In Packed32RowACColB layout, 8x16 FP16 accumulator components are packed in
// 4 row-major dwords per lane with lanes 0..7 holding even rows and lanes
// 8..15 holding odd rows. Transpose back to per-lane OpenCL column vectors
// (lane l receives column l, rows 0..7).
MatrixMadLowerer::MaterializedMat MatrixMadLowerer::untransposePacked32F16Acc(
    Value *LoVec, Value *HiVec, Function *CallerFn, IRBuilder<> &B) {
  Value *LoI32 = B.CreateBitCast(LoVec, Vec2Int32Ty);
  Value *HiI32 = B.CreateBitCast(HiVec, Vec2Int32Ty);
  Value *Packed = B.CreateShuffleVector(LoI32, HiI32, {0, 1, 2, 3});
  LaneShuffleInfo Info = getLaneInfo(CallerFn);
  Function *ShufFn = getSubGroupShuffleVec4Fn();
  Value *EvenW = createSpirFuncCall(B, ShufFn, {Packed, Info.EvenSrcLane});
  Value *OddW = createSpirFuncCall(B, ShufFn, {Packed, Info.OddSrcLane});
  auto *Vec2HalfTy = FixedVectorType::get(HalfTy, 2);
  Value *Rows[8];
  for (unsigned i = 0; i < 4; ++i) {
    Value *EvenWord = B.CreateExtractElement(EvenW, B.getInt32(i));
    Value *OddWord = B.CreateExtractElement(OddW, B.getInt32(i));
    Value *EvenPair = B.CreateBitCast(EvenWord, Vec2HalfTy);
    Value *OddPair = B.CreateBitCast(OddWord, Vec2HalfTy);
    Value *EvenLo = B.CreateExtractElement(EvenPair, B.getInt32(0));
    Value *EvenHi = B.CreateExtractElement(EvenPair, B.getInt32(1));
    Value *OddLo = B.CreateExtractElement(OddPair, B.getInt32(0));
    Value *OddHi = B.CreateExtractElement(OddPair, B.getInt32(1));
    Rows[2 * i] = B.CreateSelect(Info.IsEvenCol, EvenLo, EvenHi);
    Rows[2 * i + 1] = B.CreateSelect(Info.IsEvenCol, OddLo, OddHi);
  }
  Value *OutLo = PoisonValue::get(Vec4AccTy);
  Value *OutHi = PoisonValue::get(Vec4AccTy);
  for (unsigned i = 0; i < 4; ++i) {
    OutLo = B.CreateInsertElement(OutLo, Rows[i], B.getInt32(i));
    OutHi = B.CreateInsertElement(OutHi, Rows[i + 4], B.getInt32(i));
  }
  return {OutLo, OutHi, cast<Instruction>(OutHi)};
}

Value *MatrixMadLowerer::emitLoadVec4sToMatC(Value *CLo, Value *CHi,
                                             Function *CallerFn,
                                             IRBuilder<> &B) {
  if (isNullConstant(CLo) && isNullConstant(CHi)) {
    return Constant::getNullValue(MatCTy);
  }
  if (UseF16Acc) {
    Value *LoI32 = B.CreateBitCast(CLo, Vec2Int32Ty);
    Value *HiI32 = B.CreateBitCast(CHi, Vec2Int32Ty);
    Value *Packed = B.CreateShuffleVector(LoI32, HiI32, {0, 1, 2, 3});
    Value *Words = buildRowMajor16Words(Packed, CallerFn, B);
    return createSpirFuncCall(B, getLoadCFn(), {Words});
  }
  return createSpirFuncCall(B, getLoadCFn(), {CLo, CHi});
}

MatrixMadLowerer::MaterializedMat
MatrixMadLowerer::emitStoreMat(Value *Mat, Function *CallerFn, IRBuilder<> &B) {
  Value *StoreCall = createSpirFuncCall(B, getStoreFn(), {Mat});
  Value *LoVec = B.CreateExtractValue(StoreCall, {0});
  Value *HiVec = B.CreateExtractValue(StoreCall, {1});
  if (UseF16Acc && UsePacked32Layout) {
    return untransposePacked32F16Acc(LoVec, HiVec, CallerFn, B);
  }
  return {LoVec, HiVec, cast<Instruction>(HiVec)};
}

Value *MatrixMadLowerer::getAccAsVec4(Value *Val, Function *CallerFn,
                                      IRBuilder<> &B) {
  if (auto It = AccMatMap.find(Val); It != AccMatMap.end()) {
    MaterializedMat MatRes = emitStoreMat(It->second.Mat, CallerFn, B);
    return (It->second.RowOffset == 0) ? MatRes.LoVec : MatRes.HiVec;
  }
  if (isNullConstant(Val)) {
    return ConstantAggregateZero::get(Vec4AccTy);
  }
  if (Val->getType() == Vec4AccTy) {
    return Val;
  }
  if (NumRows == 4 && ConvertHalfAcc) {
    return B.CreateFPExt(Val, Vec4AccTy);
  }
  Value *Vec = ConstantAggregateZero::get(Vec4AccTy);
  for (unsigned r = 0; r < std::min(NumRows, 4u); ++r) {
    Value *Elem =
        (NumRows == 1) ? Val : B.CreateExtractElement(Val, B.getInt32(r));
    if (ConvertHalfAcc) {
      Elem = B.CreateFPExt(Elem, ElemCTy);
    }
    Vec = B.CreateInsertElement(Vec, Elem, B.getInt32(r));
  }
  return Vec;
}

Value *MatrixMadLowerer::getMatC(Value *Val, Function *CallerFn,
                                 IRBuilder<> &B) {
  if (auto It = AccMatMap.find(Val); It != AccMatMap.end()) {
    if (It->second.RowOffset == 0) {
      return It->second.Mat;
    }
    MaterializedMat MatRes = emitStoreMat(It->second.Mat, CallerFn, B);
    return emitLoadVec4sToMatC(
        MatRes.HiVec, ConstantAggregateZero::get(Vec4AccTy), CallerFn, B);
  }
  if (isNullConstant(Val)) {
    return Constant::getNullValue(MatCTy);
  }
  if (NumRows == 8) {
    Value *CLo = B.CreateShuffleVector(Val, {0, 1, 2, 3});
    Value *CHi = B.CreateShuffleVector(Val, {4, 5, 6, 7});
    if (ConvertHalfAcc) {
      CLo = B.CreateFPExt(CLo, Vec4AccTy);
      CHi = B.CreateFPExt(CHi, Vec4AccTy);
    }
    return emitLoadVec4sToMatC(CLo, CHi, CallerFn, B);
  }
  Value *CLo = getAccAsVec4(Val, CallerFn, B);
  return emitLoadVec4sToMatC(CLo, ConstantAggregateZero::get(Vec4AccTy),
                             CallerFn, B);
}

Value *MatrixMadLowerer::getPairedMatC(Value *ValLo, Value *ValHi,
                                       Function *CallerFn, IRBuilder<> &B) {
  if (isNullConstant(ValLo) && isNullConstant(ValHi)) {
    return Constant::getNullValue(MatCTy);
  }
  auto ItLo = AccMatMap.find(ValLo);
  auto ItHi = AccMatMap.find(ValHi);
  if (ItLo != AccMatMap.end() && ItHi != AccMatMap.end() &&
      ItLo->second.RowOffset == 0 && ItHi->second.RowOffset == 4 &&
      ItLo->second.Mat == ItHi->second.Mat) {
    return ItLo->second.Mat;
  }
  Value *CLo = getAccAsVec4(ValLo, CallerFn, B);
  Value *CHi = getAccAsVec4(ValHi, CallerFn, B);
  return emitLoadVec4sToMatC(CLo, CHi, CallerFn, B);
}

Value *MatrixMadLowerer::emitValFromStoreRes(const MaterializedMat &MatRes,
                                             unsigned RowOffset,
                                             IRBuilder<> &B) {
  Value *LoVec = (RowOffset == 0) ? MatRes.LoVec : MatRes.HiVec;
  if (NumRows == 4) {
    return ConvertHalfAcc ? B.CreateFPTrunc(LoVec, CallRetTy) : LoVec;
  }
  if (NumRows == 1) {
    Value *Elem = B.CreateExtractElement(LoVec, B.getInt32(0));
    return ConvertHalfAcc ? B.CreateFPTrunc(Elem, CallRetTy) : Elem;
  }
  Value *HiVec = (NumRows > 4) ? MatRes.HiVec : nullptr;
  Value *Res = PoisonValue::get(CallRetTy);
  for (unsigned r = 0; r < NumRows; ++r) {
    Value *SrcVec = (r < 4) ? LoVec : HiVec;
    Value *Elem = B.CreateExtractElement(SrcVec, B.getInt32(r & 3));
    if (ConvertHalfAcc) {
      Elem = B.CreateFPTrunc(Elem, CallRetTy->getScalarType());
    }
    Res = B.CreateInsertElement(Res, Elem, B.getInt32(r));
  }
  return Res;
}

Value *MatrixMadLowerer::packASlice(Value *A, IRBuilder<> &B) {
  Value *ASlice = ConstantAggregateZero::get(Vec4Int32Ty);
  for (unsigned i = 0; i < NumADwords; ++i) {
    unsigned r0 = 2 * i;
    unsigned r1 = 2 * i + 1;
    Value *PairVec = PoisonValue::get(Vec2Int16Ty);
    if (NumRows == 1) {
      PairVec = B.CreateInsertElement(PairVec, A, B.getInt32(0));
      PairVec = B.CreateInsertElement(PairVec, B.getInt16(0), B.getInt32(1));
    } else if (r1 < NumRows) {
      PairVec = B.CreateShuffleVector(
          A, {static_cast<int>(r0), static_cast<int>(r1)});
    } else {
      Value *Elem0 = B.CreateExtractElement(A, B.getInt32(r0));
      PairVec = B.CreateInsertElement(PairVec, Elem0, B.getInt32(0));
      PairVec = B.CreateInsertElement(PairVec, B.getInt16(0), B.getInt32(1));
    }
    Value *Pair = B.CreateBitCast(PairVec, Int32Ty);
    ASlice = B.CreateInsertElement(ASlice, Pair, B.getInt32(i));
  }
  return ASlice;
}

Value *MatrixMadLowerer::emitScalarShuffle(Value *Val, Value *Lane,
                                           IRBuilder<> &SB) {
  Function *ShufFn = getSubGroupShuffleI32Fn();
  if (Val->getType()->isIntegerTy(32)) {
    return createSpirFuncCall(SB, ShufFn, {Val, Lane});
  }
  assert(Val->getType()->isIntegerTy(64));
  Value *Lo = SB.CreateTrunc(Val, Int32Ty);
  Value *Hi = SB.CreateTrunc(SB.CreateLShr(Val, SB.getInt64(32)), Int32Ty);
  Value *LoS = createSpirFuncCall(SB, ShufFn, {Lo, Lane});
  Value *HiS = createSpirFuncCall(SB, ShufFn, {Hi, Lane});
  Value *Lo64 = SB.CreateZExt(LoS, Val->getType());
  Value *Hi64 = SB.CreateShl(SB.CreateZExt(HiS, Val->getType()),
                             ConstantInt::get(Val->getType(), 32));
  return SB.CreateOr(Lo64, Hi64);
}

bool MatrixMadLowerer::isOnlyUsedAsMadA(CallInst *BR) const {
  SmallVector<Value *, 4> Worklist = {BR};
  while (!Worklist.empty()) {
    Value *V = Worklist.pop_back_val();
    for (Use &U : V->uses()) {
      User *Usr = U.getUser();
      if (auto *BC = dyn_cast<BitCastInst>(Usr)) {
        Worklist.push_back(BC);
      } else if (auto *UCI = dyn_cast<CallInst>(Usr)) {
        if (!MadCallSet.count(UCI) || U.getOperandNo() != 0) {
          return false;
        }
      } else {
        return false;
      }
    }
  }
  return true;
}

bool MatrixMadLowerer::matchHoistableLoopIdxPhi(PHINode *P,
                                                DirectLoadAnalysis &Analysis,
                                                DominatorTree &DT,
                                                PostDominatorTree &PDT) {
  if (Analysis.HoistablePhis.count(P)) {
    return true;
  }
  if ((!P->getType()->isIntegerTy(32) && !P->getType()->isIntegerTy(64)) ||
      P->getNumIncomingValues() != 2) {
    return false;
  }
  BasicBlock *LoopBB = P->getParent();
  if (pred_size(LoopBB) != 2) {
    return false;
  }
  auto IsUniform = [&](Value *V) {
    return isSubgroupUniform(V, Analysis.CallerFn, DT, PDT, UsePacked32Layout);
  };
  if (Analysis.LI->getParent() != LoopBB &&
      !isControlFlowSubgroupUniform(LoopBB, Analysis.LI->getParent(), DT, PDT,
                                    IsUniform)) {
    return false;
  }

  BasicBlock *InBB0 = P->getIncomingBlock(0);
  BasicBlock *InBB1 = P->getIncomingBlock(1);
  bool Dom0 = DT.dominates(LoopBB, InBB0);
  bool Dom1 = DT.dominates(LoopBB, InBB1);
  if (Dom0 == Dom1) {
    return false;
  }
  unsigned PreIdx = Dom0 ? 1 : 0;
  unsigned LatchIdx = Dom0 ? 0 : 1;
  BasicBlock *PreheaderBB = P->getIncomingBlock(PreIdx);
  BasicBlock *LatchBB = P->getIncomingBlock(LatchIdx);
  if (!DT.isReachableFromEntry(PreheaderBB) ||
      !isTerminatorSubgroupUniform(PreheaderBB->getTerminator(), IsUniform) ||
      !checkPhiControlFlowUniform(P, DT, PDT, IsUniform)) {
    return false;
  }

  auto *StepBO = dyn_cast<BinaryOperator>(P->getIncomingValue(LatchIdx));
  if (!StepBO) {
    return false;
  }
  Value *StepVal = nullptr;
  bool PhiOnLHS = true;
  if (StepBO->getOpcode() == Instruction::Add) {
    if (StepBO->getOperand(0) == P && IsUniform(StepBO->getOperand(1))) {
      StepVal = StepBO->getOperand(1);
      PhiOnLHS = true;
    } else if (StepBO->getOperand(1) == P && IsUniform(StepBO->getOperand(0))) {
      StepVal = StepBO->getOperand(0);
      PhiOnLHS = false;
    } else {
      return false;
    }
  } else if (StepBO->getOpcode() == Instruction::Sub &&
             StepBO->getOperand(0) == P && IsUniform(StepBO->getOperand(1))) {
    StepVal = StepBO->getOperand(1);
    PhiOnLHS = true;
  } else {
    return false;
  }

  Analysis.HoistablePhis[P] = {
      PreheaderBB, LatchBB, P->getIncomingValue(PreIdx),
      StepBO,      StepVal, PhiOnLHS};
  return true;
}

int MatrixMadLowerer::classifySimdIdPtrExpr(Value *V,
                                            DirectLoadAnalysis &Analysis,
                                            DominatorTree &DT,
                                            PostDominatorTree &PDT,
                                            unsigned &Nodes, bool &SawSimdId) {
  if (auto It = Analysis.DepMap.find(V); It != Analysis.DepMap.end()) {
    return It->second;
  }
  if (isSimdIdCall(V)) {
    SawSimdId = true;
    Analysis.DepMap[V] = 1;
    return 1;
  }
  if (Nodes >= 32) {
    Analysis.DepMap[V] = -1;
    return -1;
  }
  ++Nodes;

  if (isPureSimdIdChainOp(V)) {
    auto *Inst = cast<Instruction>(V);
    int Res = 0;
    for (Value *Op : Inst->operands()) {
      int OpDep =
          classifySimdIdPtrExpr(Op, Analysis, DT, PDT, Nodes, SawSimdId);
      if (OpDep < 0) {
        Analysis.DepMap[V] = -1;
        return -1;
      }
      if (OpDep == 1) {
        Res = 1;
      }
    }
    Analysis.DepMap[V] = Res;
    return Res;
  }
  if (isSubgroupUniform(V, Analysis.CallerFn, DT, PDT, UsePacked32Layout)) {
    Analysis.DepMap[V] = 0;
    return 0;
  }
  if (auto *PN = dyn_cast<PHINode>(V);
      PN && matchHoistableLoopIdxPhi(PN, Analysis, DT, PDT)) {
    Analysis.DepMap[V] = 1;
    return 1;
  }
  Analysis.DepMap[V] = -1;
  return -1;
}

PHINode *MatrixMadLowerer::getOrCreateHoistedLoopPhi(
    PHINode *P, uint64_t SimdScale, bool IsC1,
    const DirectLoadAnalysis &Analysis) {
  auto &Pair = HoistedLoopIdxPhiCache[{P, SimdScale}];
  if (!Pair.first) {
    const HoistableLoopIdxInfo &HInfo = Analysis.HoistablePhis.find(P)->second;
    IRBuilder<> PreB(HInfo.PreheaderBB->getTerminator());
    Value *InitC0 = emitScalarShuffle(HInfo.InitVal, Analysis.Info.C0, PreB);
    Value *InitC1 = emitScalarShuffle(HInfo.InitVal, Analysis.Info.C1, PreB);
    if (SimdScale > 0) {
      Value *Lane0 = PreB.CreateZExtOrTrunc(Analysis.Info.C0, P->getType());
      Value *Lane1 = PreB.CreateZExtOrTrunc(Analysis.Info.C1, P->getType());
      Lane0 = scaleIndexByConstant(PreB, Lane0, SimdScale);
      Lane1 = scaleIndexByConstant(PreB, Lane1, SimdScale);
      InitC0 = PreB.CreateAdd(InitC0, Lane0);
      InitC1 = PreB.CreateAdd(InitC1, Lane1);
    }
    IRBuilder<> PhiB(P);
    PHINode *PhiC0 = PhiB.CreatePHI(P->getType(), 2);
    PHINode *PhiC1 = PhiB.CreatePHI(P->getType(), 2);
    IRBuilder<> StepB(HInfo.StepBO);
    Value *NextC0 = StepB.CreateBinOp(HInfo.StepBO->getOpcode(),
                                      HInfo.PhiOnLHS ? PhiC0 : HInfo.StepVal,
                                      HInfo.PhiOnLHS ? HInfo.StepVal : PhiC0);
    Value *NextC1 = StepB.CreateBinOp(HInfo.StepBO->getOpcode(),
                                      HInfo.PhiOnLHS ? PhiC1 : HInfo.StepVal,
                                      HInfo.PhiOnLHS ? HInfo.StepVal : PhiC1);
    PhiC0->addIncoming(InitC0, HInfo.PreheaderBB);
    PhiC0->addIncoming(NextC0, HInfo.LatchBB);
    PhiC1->addIncoming(InitC1, HInfo.PreheaderBB);
    PhiC1->addIncoming(NextC1, HInfo.LatchBB);
    Pair = {PhiC0, PhiC1};
  }
  return IsC1 ? Pair.second : Pair.first;
}

Value *MatrixMadLowerer::cloneSimdIdExprForLane(
    Value *V, Value *LaneVal, bool IsC1, const DirectLoadAnalysis &Analysis,
    IRBuilder<> &LB, DenseMap<Value *, Value *> &CloneMap) {
  if (Analysis.DepMap.lookup(V) == 0) {
    return V;
  }
  if (auto It = CloneMap.find(V); It != CloneMap.end()) {
    return It->second;
  }
  if (isSimdIdCall(V)) {
    CloneMap[V] = LaneVal;
    return LaneVal;
  }
  if (auto *PN = dyn_cast<PHINode>(V); PN && Analysis.HoistablePhis.count(PN)) {
    Value *Hoisted =
        getOrCreateHoistedLoopPhi(PN, /*SimdScale=*/0, IsC1, Analysis);
    CloneMap[V] = Hoisted;
    return Hoisted;
  }

  auto *Inst = cast<Instruction>(V);
  DeadPtrCandidates.insert(Inst);
  Value *NewVal = nullptr;
  if (auto *BO = dyn_cast<BinaryOperator>(Inst)) {
    Value *L = cloneSimdIdExprForLane(BO->getOperand(0), LaneVal, IsC1,
                                      Analysis, LB, CloneMap);
    Value *R = cloneSimdIdExprForLane(BO->getOperand(1), LaneVal, IsC1,
                                      Analysis, LB, CloneMap);
    NewVal = LB.CreateBinOp(BO->getOpcode(), L, R);
  } else if (auto *Cast = dyn_cast<CastInst>(Inst)) {
    Value *Op = cloneSimdIdExprForLane(Cast->getOperand(0), LaneVal, IsC1,
                                       Analysis, LB, CloneMap);
    NewVal = LB.CreateCast(Cast->getOpcode(), Op, Cast->getType());
  } else if (auto *FI = dyn_cast<FreezeInst>(Inst)) {
    Value *Op = cloneSimdIdExprForLane(FI->getOperand(0), LaneVal, IsC1,
                                       Analysis, LB, CloneMap);
    NewVal = LB.CreateFreeze(Op);
  } else if (auto *GEP = dyn_cast<GetElementPtrInst>(Inst)) {
    Value *NewPtr = cloneSimdIdExprForLane(GEP->getPointerOperand(), LaneVal,
                                           IsC1, Analysis, LB, CloneMap);
    SmallVector<Value *, 4> NewIdxs;
    for (Value *Idx : GEP->indices()) {
      NewIdxs.push_back(
          cloneSimdIdExprForLane(Idx, LaneVal, IsC1, Analysis, LB, CloneMap));
    }
    NewVal = LB.CreateGEP(GEP->getSourceElementType(), NewPtr, NewIdxs);
    if (GEP->isInBounds()) {
      cast<GetElementPtrInst>(NewVal)->setIsInBounds(true);
    }
  } else {
    llvm_unreachable("Unexpected instruction in SimdId ptr chain");
  }
  CloneMap[V] = NewVal;
  return NewVal;
}

void MatrixMadLowerer::planFlattenedGepFolding(
    const DirectLoadAnalysis &Analysis, DirectLoadGepPlan &Plan) {
  const DataLayout &DL = M.getDataLayout();
  unsigned IdxBits = DL.getIndexTypeSizeInBits(Plan.GepBase->getType());
  Plan.IdxTy = IntegerType::get(C, IdxBits);

  Plan.PeeledIdxs.reserve(Plan.GepChain.size());
  for (size_t idx = 0; idx < Plan.GepChain.size(); ++idx) {
    GetElementPtrInst *G = Plan.GepChain[idx];
    PeeledIdx P = peelIdxConst(G->getOperand(1), IdxBits);
    Plan.PeeledIdxs.push_back(P);
    if (Plan.PhiGepIdx < 0 && P.ConstOff == 0 && P.Base == G->getOperand(1)) {
      if (auto *PN = dyn_cast<PHINode>(P.Base);
          PN && Analysis.HoistablePhis.count(PN) &&
          PN->getType() == Plan.IdxTy &&
          DL.getTypeAllocSize(G->getSourceElementType()) == Plan.FlatElemSize) {
        Plan.PhiGepIdx = static_cast<int>(idx);
      }
    }
    if (Plan.SimdGepIdx < 0 && P.Base && isSimdIdCall(P.Base)) {
      Plan.SimdGepIdx = static_cast<int>(idx);
    }
  }
  Plan.FoldSimdIntoPhi = (Plan.PhiGepIdx >= 0 && Plan.SimdGepIdx >= 0 &&
                          Plan.PhiGepIdx != Plan.SimdGepIdx);
  if (Plan.FoldSimdIntoPhi) {
    Plan.FoldedSimdScale =
        DL.getTypeAllocSize(
            Plan.GepChain[Plan.SimdGepIdx]->getSourceElementType()) /
        Plan.FlatElemSize;
  }
}

// Inspect the GEP chain to:
// 1. Emit scalar i32 GEPs and loads directly off the base pointer when a
//    wider direct load (e.g., short4/short8) addresses a 32-bit element
//    buffer (e.g., uint* weights), preventing ReplacePointerBitcastPass
//    from decomposing wider loads into byte loads.
// 2. Flatten single-index GEP chains and fold C0/C1 into hoisted loop index
//    PHIs while peeling constant offsets out to the outermost add, avoiding
//    hoisted per-load offset vector registers and enabling immediate
//    base+offset addressing in backend drivers.
MatrixMadLowerer::DirectLoadGepPlan MatrixMadLowerer::analyzeDirectLoadGepChain(
    Value *Ptr, const DirectLoadAnalysis &Analysis) {
  const DataLayout &DL = M.getDataLayout();
  DirectLoadGepPlan Plan;
  bool AllSingleIdxSized = true;
  bool AllDiv4Geps = (NumADwords > 1);
  bool HasI32Gep = false;
  Value *Cur = Ptr;

  while (auto *G = dyn_cast<GetElementPtrInst>(Cur)) {
    Plan.GepChain.push_back(G);
    Plan.AllInBounds &= G->isInBounds();
    if (!isSingleIntIndexGEP(G) || !G->getSourceElementType()->isSized()) {
      AllSingleIdxSized = false;
      AllDiv4Geps = false;
    } else {
      uint64_t ElemSize = DL.getTypeAllocSize(G->getSourceElementType());
      if (ElemSize == 0) {
        AllSingleIdxSized = false;
        AllDiv4Geps = false;
      } else if ((ElemSize % 4) != 0) {
        AllDiv4Geps = false;
      } else if (ElemSize == 4) {
        HasI32Gep = true;
      }
    }
    Cur = G->getPointerOperand();
  }
  Plan.GepBase = Cur;

  bool UniformGepBase = !Plan.GepChain.empty() &&
                        Analysis.DepMap.count(Plan.GepBase) &&
                        Analysis.DepMap.lookup(Plan.GepBase) == 0;
  if (AllDiv4Geps && UniformGepBase) {
    if (HasI32Gep) {
      Plan.UseScalarI32Loads = true;
    } else {
      DenseMap<Value *, Type *> TypeCache;
      if (Type *BaseTy = clspv::InferType(Plan.GepBase, C, &TypeCache);
          BaseTy && BaseTy->isSized() && DL.getTypeAllocSize(BaseTy) == 4) {
        Plan.UseScalarI32Loads = true;
      }
    }
  }

  uint64_t BaseElemSize =
      (AllSingleIdxSized && UniformGepBase)
          ? DL.getTypeAllocSize(Plan.GepChain.back()->getSourceElementType())
          : 0;
  if (!Plan.UseScalarI32Loads && AllSingleIdxSized && UniformGepBase &&
      BaseElemSize == static_cast<uint64_t>(NumADwords) * 4) {
    Plan.UseFlattenedBaseGep = true;
    for (GetElementPtrInst *G : Plan.GepChain) {
      if (DL.getTypeAllocSize(G->getSourceElementType()) % BaseElemSize != 0) {
        Plan.UseFlattenedBaseGep = false;
        break;
      }
    }
  }

  if (!Plan.UseScalarI32Loads && !Plan.UseFlattenedBaseGep) {
    return Plan;
  }

  Plan.FlatElemSize = Plan.UseScalarI32Loads ? 4 : BaseElemSize;
  Plan.FlatElemTy = Plan.UseScalarI32Loads
                        ? static_cast<Type *>(Int32Ty)
                        : Plan.GepChain.back()->getSourceElementType();
  planFlattenedGepFolding(Analysis, Plan);
  return Plan;
}

Value *MatrixMadLowerer::padLoadedWordsToVec4(Value *Loaded, IRBuilder<> &LB) {
  if (NumADwords == 4) {
    return Loaded;
  }
  Value *Vec = ConstantAggregateZero::get(Vec4Int32Ty);
  if (NumADwords == 1) {
    return LB.CreateInsertElement(Vec, Loaded, LB.getInt32(0));
  }
  for (unsigned i = 0; i < NumADwords; ++i) {
    Value *Elem = LB.CreateExtractElement(Loaded, LB.getInt32(i));
    Vec = LB.CreateInsertElement(Vec, Elem, LB.getInt32(i));
  }
  return Vec;
}

void MatrixMadLowerer::recordPeeledIdxDeadCandidates(Value *OrigIdx,
                                                     Value *PeeledBase) {
  if (PeeledBase == OrigIdx) {
    return;
  }
  auto *OrigI = dyn_cast<Instruction>(OrigIdx);
  if (!OrigI) {
    return;
  }
  DeadPtrCandidates.insert(OrigI);
  if (auto *CastI = dyn_cast<CastInst>(OrigI)) {
    if (auto *InnerI = dyn_cast<Instruction>(CastI->getOperand(0))) {
      DeadPtrCandidates.insert(InnerI);
    }
  }
}

std::pair<Value *, int64_t> MatrixMadLowerer::buildFlattenedLaneIdx(
    const DirectLoadAnalysis &Analysis, const DirectLoadGepPlan &Plan,
    Value *LaneVal, bool IsC1, IRBuilder<> &LB) {
  const DataLayout &DL = M.getDataLayout();
  DenseMap<Value *, Value *> CloneMap;
  Value *DynFlatIdx = nullptr;
  int64_t ConstFlatOff = 0;
  for (int idx = static_cast<int>(Plan.GepChain.size()) - 1; idx >= 0; --idx) {
    GetElementPtrInst *G = Plan.GepChain[idx];
    const PeeledIdx &P = Plan.PeeledIdxs[idx];
    uint64_t Scale =
        DL.getTypeAllocSize(G->getSourceElementType()) / Plan.FlatElemSize;
    recordPeeledIdxDeadCandidates(G->getOperand(1), P.Base);
    ConstFlatOff += P.ConstOff * static_cast<int64_t>(Scale);
    if (Plan.FoldSimdIntoPhi && idx == Plan.SimdGepIdx) {
      continue;
    }
    if (Plan.FoldSimdIntoPhi && idx == Plan.PhiGepIdx) {
      Value *Hoisted = getOrCreateHoistedLoopPhi(
          cast<PHINode>(P.Base), Plan.FoldedSimdScale, IsC1, Analysis);
      DynFlatIdx = DynFlatIdx ? LB.CreateAdd(DynFlatIdx, Hoisted) : Hoisted;
      continue;
    }
    if (!P.Base) {
      continue;
    }
    Value *Idx =
        cloneSimdIdExprForLane(P.Base, LaneVal, IsC1, Analysis, LB, CloneMap);
    Idx = P.ZeroExtend ? LB.CreateZExtOrTrunc(Idx, Plan.IdxTy)
                       : LB.CreateSExtOrTrunc(Idx, Plan.IdxTy);
    Idx = scaleIndexByConstant(LB, Idx, Scale);
    DynFlatIdx = DynFlatIdx ? LB.CreateAdd(DynFlatIdx, Idx) : Idx;
  }
  return {DynFlatIdx, ConstFlatOff};
}

Value *MatrixMadLowerer::buildOffsetIndex(Value *DynIdx, int64_t ConstOff,
                                          Type *IdxTy, IRBuilder<> &LB) {
  if (!DynIdx) {
    return ConstantInt::getSigned(IdxTy, ConstOff);
  }
  if (ConstOff == 0) {
    return DynIdx;
  }
  return LB.CreateAdd(DynIdx, ConstantInt::getSigned(IdxTy, ConstOff));
}

Value *MatrixMadLowerer::emitScalarI32LaneLoad(
    const DirectLoadAnalysis &Analysis, const DirectLoadGepPlan &Plan,
    Value *LaneVal, bool IsC1, Align ScalarAlign, IRBuilder<> &LB) {
  auto [DynIdx, ConstOff] =
      buildFlattenedLaneIdx(Analysis, Plan, LaneVal, IsC1, LB);
  Value *Vec = ConstantAggregateZero::get(Vec4Int32Ty);
  for (unsigned i = 0; i < NumADwords; ++i) {
    int64_t TotalConst = ConstOff + static_cast<int64_t>(i);
    Value *WordIdx = buildOffsetIndex(DynIdx, TotalConst, Plan.IdxTy, LB);
    Value *WordPtr =
        Plan.AllInBounds
            ? clspv::CreateInBoundsGEP(LB, Int32Ty, Plan.GepBase, WordIdx)
            : clspv::CreateGEP(LB, Int32Ty, Plan.GepBase, WordIdx);
    Value *Word = LB.CreateAlignedLoad(Int32Ty, WordPtr, ScalarAlign);
    Vec = LB.CreateInsertElement(Vec, Word, LB.getInt32(i));
  }
  return Vec;
}

Value *MatrixMadLowerer::emitFlattenedVectorLaneLoad(
    const DirectLoadAnalysis &Analysis, const DirectLoadGepPlan &Plan,
    Value *LaneVal, bool IsC1, Type *LoadVecTy, IRBuilder<> &LB) {
  auto [DynIdx, ConstOff] =
      buildFlattenedLaneIdx(Analysis, Plan, LaneVal, IsC1, LB);
  Value *ElemIdx = buildOffsetIndex(DynIdx, ConstOff, Plan.IdxTy, LB);
  Value *LanePtr =
      Plan.AllInBounds
          ? clspv::CreateInBoundsGEP(LB, Plan.FlatElemTy, Plan.GepBase, ElemIdx)
          : clspv::CreateGEP(LB, Plan.FlatElemTy, Plan.GepBase, ElemIdx);
  return padLoadedWordsToVec4(
      LB.CreateAlignedLoad(LoadVecTy, LanePtr, Analysis.LI->getAlign()), LB);
}

std::pair<Value *, Value *> MatrixMadLowerer::emitFlattenedDirectLaneLoads(
    const DirectLoadAnalysis &Analysis, const DirectLoadGepPlan &Plan,
    IRBuilder<> &LB) {
  for (GetElementPtrInst *G : Plan.GepChain) {
    DeadPtrCandidates.insert(G);
  }
  if (Plan.UseScalarI32Loads) {
    Align ScalarAlign = std::min(Analysis.LI->getAlign(), Align(4));
    return {emitScalarI32LaneLoad(Analysis, Plan, Analysis.Info.C0,
                                  /*IsC1=*/false, ScalarAlign, LB),
            emitScalarI32LaneLoad(Analysis, Plan, Analysis.Info.C1,
                                  /*IsC1=*/true, ScalarAlign, LB)};
  }
  Type *LoadVecTy =
      (NumADwords == 1)
          ? static_cast<Type *>(Int32Ty)
          : static_cast<Type *>(FixedVectorType::get(Int32Ty, NumADwords));
  return {emitFlattenedVectorLaneLoad(Analysis, Plan, Analysis.Info.C0,
                                      /*IsC1=*/false, LoadVecTy, LB),
          emitFlattenedVectorLaneLoad(Analysis, Plan, Analysis.Info.C1,
                                      /*IsC1=*/true, LoadVecTy, LB)};
}

// Directly load columns C0 and C1 from race-free __global/__local/__constant
// Matrix A loads indexed by get_sub_group_local_id(), eliminating per-dword
// subgroup shuffles inside inner loops. If a loop-stepped base index PHI has
// a non-uniform initial value (e.g., get_global_id(1) without
// reqd_work_group_size) and a uniform stride, hoist a single pair of scalar
// shuffles of the initial index to the loop preheader.
std::pair<Value *, Value *>
MatrixMadLowerer::tryLoadDirectLanePair(Value *AVal, CallInst *AnchorCI) {
  if (NumRows != 2 && NumRows != 4 && NumRows != 8) {
    return {nullptr, nullptr};
  }
  auto *LI = dyn_cast<LoadInst>(stripBitCasts(AVal));
  if (!LI) {
    return {nullptr, nullptr};
  }
  Function *CallerFn = LI->getFunction();
  if (CallerFn != AnchorCI->getFunction()) {
    return {nullptr, nullptr};
  }
  DominatorTree &DT = getDomTree(CallerFn);
  PostDominatorTree &PDT = getPostDomTree(CallerFn);
  tryLowerLoopPtrPhi(LI->getPointerOperand(), M, DT, DeadPtrCandidates);

  if (auto It = DirectLaneLoadCache.find(LI); It != DirectLaneLoadCache.end()) {
    return It->second;
  }

  unsigned AS = LI->getPointerAddressSpace();
  if (!LI->isSimple() || LI->isVolatile() ||
      (AS != AddressSpace::Global && AS != AddressSpace::Constant &&
       AS != AddressSpace::Local) ||
      M.getDataLayout().getTypeStoreSize(LI->getType()) != NumRows * 2) {
    return {nullptr, nullptr};
  }
  auto IsUniform = [&](Value *V) {
    return isSubgroupUniform(V, CallerFn, DT, PDT, UsePacked32Layout);
  };
  if (LI->getParent() != AnchorCI->getParent() &&
      !isControlFlowSubgroupUniform(LI->getParent(), AnchorCI->getParent(), DT,
                                    PDT, IsUniform)) {
    return {nullptr, nullptr};
  }
  if (!isMemoryRaceFreeForCrossLaneLoad(LI, UsePacked32Layout)) {
    return {nullptr, nullptr};
  }

  Value *Ptr = LI->getPointerOperand();
  if (!isa<GetElementPtrInst>(Ptr)) {
    return {nullptr, nullptr};
  }

  DirectLoadAnalysis Analysis{LI, CallerFn, {}, {}, {}};
  unsigned Nodes = 0;
  bool SawSimdId = false;
  if (classifySimdIdPtrExpr(Ptr, Analysis, DT, PDT, Nodes, SawSimdId) != 1 ||
      !SawSimdId) {
    return {nullptr, nullptr};
  }
  Analysis.Info = getLaneInfo(CallerFn);

  IRBuilder<> LB(LI);
  DirectLoadGepPlan Plan = analyzeDirectLoadGepChain(Ptr, Analysis);
  std::pair<Value *, Value *> Res;
  if (Plan.UseScalarI32Loads || Plan.UseFlattenedBaseGep) {
    Res = emitFlattenedDirectLaneLoads(Analysis, Plan, LB);
  } else {
    DenseMap<Value *, Value *> CloneMap0, CloneMap1;
    Value *PtrC0 = cloneSimdIdExprForLane(Ptr, Analysis.Info.C0, /*IsC1=*/false,
                                          Analysis, LB, CloneMap0);
    Value *PtrC1 = cloneSimdIdExprForLane(Ptr, Analysis.Info.C1, /*IsC1=*/true,
                                          Analysis, LB, CloneMap1);
    Type *LoadVecTy =
        (NumADwords == 1)
            ? static_cast<Type *>(Int32Ty)
            : static_cast<Type *>(FixedVectorType::get(Int32Ty, NumADwords));
    LoadInst *LoadC0 = LB.CreateAlignedLoad(LoadVecTy, PtrC0, LI->getAlign());
    LoadInst *LoadC1 = LB.CreateAlignedLoad(LoadVecTy, PtrC1, LI->getAlign());
    Res = {padLoadedWordsToVec4(LoadC0, LB), padLoadedWordsToVec4(LoadC1, LB)};
  }
  DirectLaneLoadCache[LI] = Res;
  DeadLoadCandidates.push_back(LI);
  return Res;
}

// In Packed32RowACColB layout, an intel_sub_group_block_read_us{2,4,8}(p)
// feeding Matrix A directly matches coalesced 32-bit loads at dword offsets
// (i * 16 + lane) for i = 0 .. NumADwords-1 (lanes 0..7 load even rows,
// lanes 8..15 load odd rows), eliminating both strided 16-bit loads and
// subgroup shuffles.
Value *MatrixMadLowerer::tryFuseBlockReadToPacked32Words(Value *AVal) {
  if (!UsePacked32Layout || (NumRows % 2) != 0) {
    return nullptr;
  }
  auto *BR = dyn_cast<CallInst>(stripBitCasts(AVal));
  if (!BR || !BR->getCalledFunction() ||
      Builtins::Lookup(BR->getCalledFunction()).getType() !=
          Builtins::kIntelSubGroupBlockRead ||
      BR->arg_size() != 1 || !BR->getArgOperand(0)->getType()->isPointerTy() ||
      !BR->getType()->getScalarType()->isIntegerTy(16)) {
    return nullptr;
  }
  auto *BRVecTy = dyn_cast<FixedVectorType>(BR->getType());
  if (!BRVecTy || BRVecTy->getNumElements() != NumRows) {
    return nullptr;
  }
  if (auto It = FusedBlockReadCache.find(BR); It != FusedBlockReadCache.end()) {
    return It->second;
  }
  if (!isOnlyUsedAsMadA(BR)) {
    return nullptr;
  }

  tryLowerLoopPtrPhi(BR->getArgOperand(0), M, getDomTree(BR->getFunction()),
                     DeadPtrCandidates);
  const DataLayout &DL = M.getDataLayout();
  Value *OrigPtr = BR->getArgOperand(0);
  unsigned IdxBits = DL.getIndexTypeSizeInBits(OrigPtr->getType());
  Type *IdxTy = IntegerType::get(C, IdxBits);

  SmallVector<Instruction *, 4> PeeledGEPs;
  auto PeeledOpt = peelConstantOffsetGEPs(OrigPtr, DL, IdxBits, /*ElemBytes=*/4,
                                          /*FailOnUnaligned=*/true, PeeledGEPs);
  if (!PeeledOpt) {
    return nullptr;
  }
  auto [BasePtr, BaseDwordOffset] = *PeeledOpt;

  IRBuilder<> LoadB(BR);
  LaneShuffleInfo Info = getLaneInfo(BR->getFunction());
  Value *LaneIdx = LoadB.CreateZExtOrTrunc(Info.LaneId, IdxTy);
  Value *Words = ConstantAggregateZero::get(Vec4Int32Ty);
  for (unsigned i = 0; i < NumADwords; ++i) {
    APInt DwordOff =
        BaseDwordOffset + APInt(IdxBits, static_cast<uint64_t>(i) * 16);
    Value *DwordIdx =
        DwordOff.isZero()
            ? LaneIdx
            : LoadB.CreateAdd(LaneIdx, ConstantInt::get(C, DwordOff));
    Value *Word = LoadB.CreateLoad(
        Int32Ty, clspv::CreateGEP(LoadB, Int32Ty, BasePtr, DwordIdx));
    Words = LoadB.CreateInsertElement(Words, Word, LoadB.getInt32(i));
  }
  FusedBlockReadCache[BR] = Words;
  DeadBlockReadCandidates.push_back(BR);
  for (Instruction *G : PeeledGEPs) {
    DeadPtrCandidates.insert(G);
  }
  return Words;
}

Value *MatrixMadLowerer::buildMatAWordsUnfused(Value *AVal, CallInst *AnchorCI,
                                               IRBuilder<> &B) {
  auto [DirectS0, DirectS1] = tryLoadDirectLanePair(AVal, AnchorCI);
  if (DirectS0) {
    return combineLanePairToRowMajor16Words(DirectS0, DirectS1,
                                            AnchorCI->getFunction(), B);
  }
  return buildRowMajor16Words(packASlice(AVal, B), AnchorCI->getFunction(), B);
}

Value *MatrixMadLowerer::buildPairedMatAWords(Value *A0, Value *A1,
                                              CallInst *AnchorCI,
                                              IRBuilder<> &B) {
  Value *W0 = tryFuseBlockReadToPacked32Words(A0);
  Value *W1 = tryFuseBlockReadToPacked32Words(A1);
  if (W0 || W1) {
    if (!W0) {
      W0 = buildMatAWordsUnfused(A0, AnchorCI, B);
    }
    if (!W1) {
      W1 = buildMatAWordsUnfused(A1, AnchorCI, B);
    }
    return B.CreateShuffleVector(W0, W1, {0, 1, 4, 5});
  }

  auto [S0_0, S1_0] = tryLoadDirectLanePair(A0, AnchorCI);
  auto [S0_1, S1_1] = tryLoadDirectLanePair(A1, AnchorCI);
  if (S0_0 || S0_1) {
    if (!S0_0) {
      std::tie(S0_0, S1_0) =
          shuffleVec4ToColPair(packASlice(A0, B), AnchorCI->getFunction(), B);
    }
    if (!S0_1) {
      std::tie(S0_1, S1_1) =
          shuffleVec4ToColPair(packASlice(A1, B), AnchorCI->getFunction(), B);
    }
    Value *S0 = B.CreateShuffleVector(S0_0, S0_1, {0, 1, 4, 5});
    Value *S1 = B.CreateShuffleVector(S1_0, S1_1, {0, 1, 4, 5});
    return combineLanePairToRowMajor16Words(S0, S1, AnchorCI->getFunction(), B);
  }

  Value *ASlice0 = packASlice(A0, B);
  Value *ASlice1 = packASlice(A1, B);
  Value *D2 = B.CreateExtractElement(ASlice1, B.getInt32(0));
  Value *D3 = B.CreateExtractElement(ASlice1, B.getInt32(1));
  Value *ASlice = B.CreateInsertElement(ASlice0, D2, B.getInt32(2));
  ASlice = B.CreateInsertElement(ASlice, D3, B.getInt32(3));
  return buildRowMajor16Words(ASlice, AnchorCI->getFunction(), B);
}

Value *MatrixMadLowerer::getMatA(Value *AVal, CallInst *AnchorCI,
                                 IRBuilder<> &B) {
  auto Key = std::make_pair(AVal, AnchorCI->getParent());
  if (auto It = MatACache.find(Key);
      It != MatACache.end() && It->second->comesBefore(AnchorCI)) {
    return It->second;
  }
  Value *Words = tryFuseBlockReadToPacked32Words(AVal);
  if (!Words) {
    Words = buildMatAWordsUnfused(AVal, AnchorCI, B);
  }
  CallInst *MatA = createSpirFuncCall(B, getLoadAFn(), {Words});
  MatACache[Key] = MatA;
  return MatA;
}

Value *MatrixMadLowerer::getPairedMatA(Value *A0, Value *A1, CallInst *AnchorCI,
                                       IRBuilder<> &B) {
  auto Key = std::make_tuple(A0, A1, AnchorCI->getParent());
  if (auto It = PairedMatACache.find(Key);
      It != PairedMatACache.end() && It->second->comesBefore(AnchorCI)) {
    return It->second;
  }
  Value *Words = buildPairedMatAWords(A0, A1, AnchorCI, B);
  CallInst *MatA = createSpirFuncCall(B, getLoadAFn(), {Words});
  PairedMatACache[Key] = MatA;
  return MatA;
}

Value *MatrixMadLowerer::getMatB(Value *BVal, CallInst *AnchorCI,
                                 IRBuilder<> &B) {
  auto Key = std::make_pair(BVal, AnchorCI->getParent());
  if (auto It = MatBCache.find(Key);
      It != MatBCache.end() && It->second->comesBefore(AnchorCI)) {
    return It->second;
  }
  Value *BLo = B.CreateShuffleVector(BVal, {0, 1, 2, 3});
  Value *BHi = B.CreateShuffleVector(BVal, {4, 5, 6, 7});
  CallInst *MatB = createSpirFuncCall(B, getLoadBFn(), {BLo, BHi});
  MatBCache[Key] = MatB;
  return MatB;
}

void MatrixMadLowerer::createPromotedMatPhis() {
  for (PHINode *Phi : PromotablePhiOrder) {
    if (!PromotablePhis.count(Phi) || PairedPhiFirst.count(Phi)) {
      continue;
    }
    IRBuilder<> PhiB(Phi);
    PHINode *MatPhi = PhiB.CreatePHI(MatCTy, Phi->getNumIncomingValues());
    AccMatMap[Phi] = {MatPhi, 0};
    if (PHINode *PhiHi = PairedPhiSecond.lookup(Phi)) {
      AccMatMap[PhiHi] = {MatPhi, 4};
    }
  }
}

void MatrixMadLowerer::lowerMadCalls() {
  for (CallInst *CI : MadCalls) {
    if (PairFirst.count(CI)) {
      continue;
    }
    if (CallInst *NextCI = PairSecond.lookup(CI)) {
      IRBuilder<> B(NextCI);
      Value *MatA = getPairedMatA(CI->getArgOperand(0),
                                  NextCI->getArgOperand(0), NextCI, B);
      Value *MatB = getMatB(CI->getArgOperand(1), NextCI, B);
      Value *MatC =
          getPairedMatC(CI->getArgOperand(2), NextCI->getArgOperand(2),
                        NextCI->getFunction(), B);
      CallInst *MulAddCall =
          createSpirFuncCall(B, CoopMatFn, {MatA, MatB, MatC});
      AccMatMap[CI] = {MulAddCall, 0};
      AccMatMap[NextCI] = {MulAddCall, 4};
      continue;
    }

    IRBuilder<> B(CI);
    Value *MatA = getMatA(CI->getArgOperand(0), CI, B);
    Value *MatB = getMatB(CI->getArgOperand(1), CI, B);
    Value *MatC = getMatC(CI->getArgOperand(2), CI->getFunction(), B);
    CallInst *MulAddCall = createSpirFuncCall(B, CoopMatFn, {MatA, MatB, MatC});
    AccMatMap[CI] = {MulAddCall, 0};
  }
}

void MatrixMadLowerer::populatePromotedMatPhis() {
  for (PHINode *Phi : PromotablePhiOrder) {
    if (!PromotablePhis.count(Phi) || PairedPhiFirst.count(Phi)) {
      continue;
    }
    auto *MatPhi = cast<PHINode>(AccMatMap[Phi].Mat);
    PHINode *PhiHi = PairedPhiSecond.lookup(Phi);
    DenseMap<BasicBlock *, Value *> IncomingMatCache;
    for (unsigned i = 0; i < Phi->getNumIncomingValues(); ++i) {
      BasicBlock *InBB = Phi->getIncomingBlock(i);
      Value *&InMat = IncomingMatCache[InBB];
      if (!InMat) {
        Value *InVal = Phi->getIncomingValue(i);
        IRBuilder<> InB(InBB->getTerminator());
        Function *CallerFn = InBB->getParent();
        InMat =
            PhiHi ? getPairedMatC(InVal, PhiHi->getIncomingValueForBlock(InBB),
                                  CallerFn, InB)
                  : getMatC(InVal, CallerFn, InB);
      }
      MatPhi->addIncoming(InMat, InBB);
    }
  }
}

// OpCooperativeMatrixStoreKHR and its subgroup barriers are convergent and
// must not be sunk into divergent control flow. Walk up the dominator tree
// to the nearest block reachable via subgroup-uniform control flow from
// Anchor's block.
BasicBlock *
MatrixMadLowerer::findUniformMaterializationBlock(Instruction *Anchor,
                                                  BasicBlock *EmitBB) {
  BasicBlock *AnchorBB = Anchor->getParent();
  Function *CallerFn = AnchorBB->getParent();
  DominatorTree &DT = getDomTree(CallerFn);
  PostDominatorTree &PDT = getPostDomTree(CallerFn);
  if (!DT.isReachableFromEntry(EmitBB) || !DT.dominates(AnchorBB, EmitBB)) {
    return AnchorBB;
  }
  auto IsUniform = [&](Value *Cond) {
    return isSubgroupUniform(Cond, CallerFn, DT, PDT, UsePacked32Layout);
  };
  while (EmitBB != AnchorBB &&
         !isControlFlowSubgroupUniform(AnchorBB, EmitBB, DT, PDT, IsUniform)) {
    DomTreeNode *Node = DT.getNode(EmitBB);
    if (!Node || !Node->getIDom()) {
      return AnchorBB;
    }
    EmitBB = Node->getIDom()->getBlock();
  }
  return EmitBB;
}

void MatrixMadLowerer::replaceExternalUses(Instruction *V) {
  CoopMatAccRef AccRef = AccMatMap[V];
  SmallVector<Use *, 8> ExtUses;
  for (Use &U : V->uses()) {
    User *Usr = U.getUser();
    if (auto *UsrPhi = dyn_cast<PHINode>(Usr);
        UsrPhi && PromotablePhis.count(UsrPhi)) {
      continue;
    }
    if (auto *UsrCI = dyn_cast<CallInst>(Usr);
        UsrCI && MadCallSet.count(UsrCI) && U.getOperandNo() == 2) {
      continue;
    }
    ExtUses.push_back(&U);
  }
  if (ExtUses.empty()) {
    return;
  }

  Instruction *Anchor = dyn_cast<Instruction>(AccRef.Mat);
  DenseMap<BasicBlock *, Value *> BBValCache;
  for (Use *U : ExtUses) {
    User *Usr = U->getUser();
    BasicBlock *EmitBB = isa<PHINode>(Usr)
                             ? cast<PHINode>(Usr)->getIncomingBlock(*U)
                             : cast<Instruction>(Usr)->getParent();
    if (Anchor) {
      EmitBB = findUniformMaterializationBlock(Anchor, EmitBB);
    }
    Value *&ConvVal = BBValCache[EmitBB];
    if (!ConvVal) {
      MaterializedMat &MatRes = StoreMatCache[{AccRef.Mat, EmitBB}];
      if (!MatRes.InsertAfter) {
        Instruction *StoreInsertPt =
            (Anchor && EmitBB == Anchor->getParent() && !isa<PHINode>(Anchor))
                ? Anchor->getNextNode()
                : &*EmitBB->getFirstInsertionPt();
        IRBuilder<> StoreB(StoreInsertPt);
        MatRes = emitStoreMat(AccRef.Mat, EmitBB->getParent(), StoreB);
      }
      IRBuilder<> ConvB(MatRes.InsertAfter->getNextNode());
      ConvVal = emitValFromStoreRes(MatRes, AccRef.RowOffset, ConvB);
    }
    U->set(ConvVal);
  }
}

void MatrixMadLowerer::replaceAllExternalUses() {
  for (CallInst *CI : MadCalls) {
    replaceExternalUses(CI);
  }
  for (PHINode *Phi : PromotablePhiOrder) {
    if (PromotablePhis.count(Phi)) {
      replaceExternalUses(Phi);
    }
  }
}

void MatrixMadLowerer::cleanupDeadInstructions() {
  for (PHINode *Phi : PromotablePhiOrder) {
    if (PromotablePhis.count(Phi)) {
      Phi->dropAllReferences();
    }
  }
  for (CallInst *CI : MadCalls) {
    CI->dropAllReferences();
  }
  for (CallInst *CI : MadCalls) {
    CI->eraseFromParent();
  }
  for (PHINode *Phi : PromotablePhiOrder) {
    if (PromotablePhis.count(Phi)) {
      Phi->eraseFromParent();
    }
  }

  for (CallInst *BR : DeadBlockReadCandidates) {
    eraseUnusedBitCasts(BR);
    if (BR->use_empty()) {
      if (auto *PtrInst = dyn_cast<Instruction>(BR->getArgOperand(0))) {
        DeadPtrCandidates.insert(PtrInst);
      }
      BR->eraseFromParent();
    }
  }

  SmallPtrSet<LoadInst *, 8> ErasedLoads;
  for (LoadInst *LI : DeadLoadCandidates) {
    if (!ErasedLoads.insert(LI).second) {
      continue;
    }
    eraseUnusedBitCasts(LI);
    if (LI->use_empty()) {
      if (auto *PtrInst = dyn_cast<Instruction>(LI->getPointerOperand())) {
        DeadPtrCandidates.insert(PtrInst);
      }
      LI->eraseFromParent();
    }
  }

  eraseDeadInstructions(DeadPtrCandidates);
}

bool lowerIntelSubGroupMatrixMad(Function &F, Builtins::BuiltinType Builtin) {
  if (Builtin == Builtins::kIntelSubGroupI8U8MatrixMadK32 ||
      Builtin == Builtins::kIntelSubGroupU8I8MatrixMadK32) {
    return emitMixedSignednessErrorStub(F, Builtin);
  }
  MatrixMadLowerer Lowerer(F, Builtin);
  return Lowerer.run();
}

} // namespace

PreservedAnalyses
clspv::LowerIntelSubgroupMatrixPass::run(Module &M, ModuleAnalysisManager &) {
  SmallVector<Function *, 8> MatrixMadFuncs;
  SmallVector<Function *, 8> BlockReadFuncs;
  for (Function &F : M) {
    if (!F.isDeclaration()) {
      continue;
    }
    auto BT = Builtins::Lookup(&F).getType();
    if (BT == Builtins::kIntelSubGroupBlockRead) {
      BlockReadFuncs.push_back(&F);
    } else if (BT == Builtins::kIntelSubGroupF16F16MatrixMadK16 ||
               BT == Builtins::kIntelSubGroupI8I8MatrixMadK32 ||
               BT == Builtins::kIntelSubGroupI8U8MatrixMadK32 ||
               BT == Builtins::kIntelSubGroupU8I8MatrixMadK32 ||
               BT == Builtins::kIntelSubGroupU8U8MatrixMadK32) {
      MatrixMadFuncs.push_back(&F);
    }
  }

  bool Changed = false;
  SmallVector<Function *, 8> DeadFuncs;
  for (Function *F : MatrixMadFuncs) {
    auto BT = Builtins::Lookup(F).getType();
    if (lowerIntelSubGroupMatrixMad(*F, BT)) {
      Changed = true;
      if (F->use_empty()) {
        DeadFuncs.push_back(F);
      }
    }
  }
  for (Function *F : BlockReadFuncs) {
    if (lowerIntelSubGroupBlockRead(*F)) {
      Changed = true;
      if (F->use_empty()) {
        DeadFuncs.push_back(F);
      }
    }
  }
  for (Function *F : DeadFuncs) {
    if (F->use_empty()) {
      F->eraseFromParent();
    }
  }

  return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
}
