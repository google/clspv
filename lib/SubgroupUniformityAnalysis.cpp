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

#include "SubgroupUniformityAnalysis.h"

#include <optional>

#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/STLFunctionalExtras.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/PostDominators.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/GlobalVariable.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Operator.h"

#include "Builtins.h"
#include "Types.h"
#include "clspv/AddressSpace.h"
#include "clspv/Option.h"

using namespace llvm;
using namespace clspv;

namespace {

using UniformInvocationIdDims = SubgroupUniformityInfo::UniformInvocationIdDims;

// Maximum number of basic blocks visited in a single control-flow region walk.
constexpr size_t kMaxControlFlowRegionBlocks = 32;

// Maximum number of unmemoized IR values visited in a single uniformity query.
constexpr unsigned kMaxUniformityQueryValues = 128;

// Returns true if Name identifies a built-in SPIR-V input/module-scope global
// whose value is identical across all lanes in a subgroup.
bool isUniformSpirvGlobal(StringRef Name) {
  return Name == "__spirv_WorkgroupSize" || Name == "__spirv_NumWorkgroups" ||
         Name == "__spirv_WorkgroupId" || Name == "__spirv_WorkDim" ||
         Name == "__spirv_GlobalOffset" || Name == "__spirv_SubgroupMaxSize";
}

// Conservatively returns true if GV's address (and, for built-in SPIR-V
// globals, its underlying value) is subgroup-uniform.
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

// Returns true if F references any OpenCL image or sampler type in its
// arguments, instructions, or instruction operands.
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

// Determines which invocation-ID dimensions (X, Y, Z) are guaranteed
// subgroup-uniform throughout F based on reqd_work_group_size metadata and
// clspv layout/workgroup options.
UniformInvocationIdDims computeUniformInvocationIdDims(const Function *F,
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

// Returns true if CI (a get_local_id or get_global_id call) queries a constant
// dimension known to be uniform in UniformDims.
bool isUniformLocalOrGlobalIdCall(const CallInst *CI,
                                  const UniformInvocationIdDims &UniformDims) {
  if (!UniformDims.any() || CI->arg_size() < 1) {
    return false;
  }
  const auto *Dim = dyn_cast<ConstantInt>(CI->getArgOperand(0));
  return Dim && Dim->getBitWidth() <= 64 &&
         UniformDims.isDimUniform(Dim->getZExtValue());
}

// Returns true if LI loads a single scalar component from
// __spirv_LocalInvocationId or __spirv_GlobalInvocationId whose dimension is
// uniform in UniformDims.
bool isUniformInvocationIdLoad(const LoadInst *LI, const Module &M,
                               const UniformInvocationIdDims &UniformDims) {
  if (!UniformDims.any()) {
    return false;
  }
  const DataLayout &DL = M.getDataLayout();
  Type *LoadTy = LI->getType();
  if (!LoadTy->isSized() || LoadTy->isVectorTy() || LoadTy->isAggregateType() ||
      DL.getTypeStoreSize(LoadTy).getFixedValue() != 4) {
    return false;
  }
  const auto *GEP = dyn_cast<GEPOperator>(LI->getPointerOperand());
  if (!GEP) {
    return false;
  }
  const auto *GV = dyn_cast<GlobalVariable>(GEP->getPointerOperand());
  if (!GV) {
    return false;
  }
  StringRef Name = GV->getName();
  if (Name != "__spirv_LocalInvocationId" &&
      Name != "__spirv_GlobalInvocationId") {
    return false;
  }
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

// Checks whether EEI extracts a component directly from a load of
// __spirv_LocalInvocationId or __spirv_GlobalInvocationId. Returns std::nullopt
// if EEI does not match that pattern; otherwise returns whether the extracted
// dimension is uniform in UniformDims.
std::optional<bool>
isUniformInvocationIdExtract(const ExtractElementInst *EEI, const Module &M,
                             const UniformInvocationIdDims &UniformDims) {
  const auto *LI = dyn_cast<LoadInst>(EEI->getVectorOperand());
  if (!LI) {
    return std::nullopt;
  }
  const auto *GV = dyn_cast<GlobalVariable>(LI->getPointerOperand());
  if (!GV) {
    return std::nullopt;
  }
  StringRef Name = GV->getName();
  if (Name != "__spirv_LocalInvocationId" &&
      Name != "__spirv_GlobalInvocationId") {
    return std::nullopt;
  }
  if (!LI->isSimple()) {
    return false;
  }
  const auto *VTy = dyn_cast<FixedVectorType>(LI->getType());
  const DataLayout &DL = M.getDataLayout();
  if (!VTy || !VTy->getElementType()->isSized() ||
      DL.getTypeStoreSize(VTy->getElementType()).getFixedValue() != 4) {
    return false;
  }
  const auto *Idx = dyn_cast<ConstantInt>(EEI->getIndexOperand());
  return Idx && Idx->getBitWidth() <= 64 &&
         UniformDims.isDimUniform(Idx->getZExtValue());
}

// Returns true if Term is an unconditional branch or a conditional
// branch/switch whose condition satisfies IsUniform.
bool isTerminatorSubgroupUniform(const Instruction *Term,
                                 function_ref<bool(const Value *)> IsUniform) {
  if (const auto *BI = dyn_cast<CondBrInst>(Term)) {
    return IsUniform(BI->getCondition());
  }
  if (const auto *SI = dyn_cast<SwitchInst>(Term)) {
    return IsUniform(SI->getCondition());
  }
  return isa<UncondBrInst>(Term);
}

// Walks backwards from Seeds until reaching RootBB or StopBB and conservatively
// returns true if every non-reconverged branch/switch terminator along the path
// has a subgroup-uniform condition. Returns false if more than
// kMaxControlFlowRegionBlocks basic blocks are visited.
bool isRegionControlFlowUniform(
    const BasicBlock *RootBB, const BasicBlock *StopBB,
    const BasicBlock *PostDomTarget, ArrayRef<const BasicBlock *> Seeds,
    bool RequireDomByRoot, bool AlwaysCheckSeedTerm, const DominatorTree &DT,
    const PostDominatorTree &PDT, function_ref<bool(const Value *)> IsUniform) {
  SmallVector<const BasicBlock *, 8> Worklist;
  SmallPtrSet<const BasicBlock *, 16> Visited;
  SmallPtrSet<const BasicBlock *, 8> SeedSet;
  for (const BasicBlock *Seed : Seeds) {
    if (DT.isReachableFromEntry(Seed) && Visited.insert(Seed).second) {
      Worklist.push_back(Seed);
      SeedSet.insert(Seed);
    }
  }
  for (size_t w = 0; w < Worklist.size(); ++w) {
    if (Visited.size() > kMaxControlFlowRegionBlocks) {
      return false;
    }
    const BasicBlock *Cur = Worklist[w];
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
    for (const BasicBlock *Pred : predecessors(Cur)) {
      if (DT.isReachableFromEntry(Pred) && Visited.insert(Pred).second) {
        Worklist.push_back(Pred);
      }
    }
  }
  return true;
}

// Conservatively returns true if control flow deciding which incoming edge of
// PN executes is subgroup-uniform from PN's immediate dominator to each
// reachable incoming block.
bool isPhiControlFlowUniformImpl(const PHINode *PN, const DominatorTree &DT,
                                 const PostDominatorTree &PDT,
                                 function_ref<bool(const Value *)> IsUniform) {
  const BasicBlock *BB = PN->getParent();
  if (!DT.isReachableFromEntry(BB)) {
    return false;
  }
  const DomTreeNode *Node = DT.getNode(BB);
  if (!Node || !Node->getIDom()) {
    return false;
  }
  const BasicBlock *IDomBB = Node->getIDom()->getBlock();
  SmallPtrSet<const BasicBlock *, 8> SeenInBBs;
  for (unsigned i = 0; i < PN->getNumIncomingValues(); ++i) {
    const BasicBlock *InBB = PN->getIncomingBlock(i);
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

// Conservatively returns true if every non-reconverged branch/switch between
// FromBB (dominating ToBB) and ToBB has a subgroup-uniform condition.
bool isControlFlowUniformImpl(const BasicBlock *FromBB, const BasicBlock *ToBB,
                              const DominatorTree &DT,
                              const PostDominatorTree &PDT,
                              function_ref<bool(const Value *)> IsUniform) {
  if (FromBB == ToBB) {
    return true;
  }
  if (!DT.isReachableFromEntry(ToBB) || !DT.dominates(FromBB, ToBB)) {
    return false;
  }
  SmallVector<const BasicBlock *, 8> Preds(predecessors(ToBB));
  return isRegionControlFlowUniform(FromBB, ToBB, ToBB, Preds,
                                    /*RequireDomByRoot=*/true,
                                    /*AlwaysCheckSeedTerm=*/false, DT, PDT,
                                    IsUniform);
}

// Returns true if loads from address space AS using a subgroup-uniform pointer
// yield a subgroup-uniform value (i.e., shared across lanes rather than
// per-invocation private or unresolved generic storage).
bool isUniformLoadAddressSpace(unsigned AS) {
  return AS == AddressSpace::Global || AS == AddressSpace::Constant ||
         AS == AddressSpace::Local || AS == AddressSpace::Uniform ||
         AS == AddressSpace::PushConstant ||
         AS == AddressSpace::StorageBuffer ||
         AS == AddressSpace::ModuleScopePrivate || AS == AddressSpace::Input;
}

// Stateful helper for a single conservative subgroup-uniformity query.
struct SubgroupUniformChecker {
  // Per-value memoization state for the current uniformity query.
  enum class UniformityState : int8_t {
    // Proven non-uniform, or conservatively treated as non-uniform (e.g., an
    // unsupported operation or an operand that exhausted the query budget).
    kNonUniform,
    // Currently active on the DFS recursion stack. Treated optimistically as
    // uniform when re-encountered to break SSA cycles (such as loop PHIs); if
    // any dependency in the cycle is non-uniform, the enclosing frame
    // overwrites the entry with kNonUniform.
    kInProgress,
    // Proven subgroup-uniform.
    kUniform,
  };

  const Module &M;
  UniformInvocationIdDims UniformDims;
  const DominatorTree &DT;
  const PostDominatorTree &PDT;

  // Memoizes uniformity outcomes for IR values visited during this query.
  DenseMap<const Value *, UniformityState> Memo;

  // Remaining count of unmemoized IR values that may be visited in this query.
  // Bounds compile-time traversal on large or deep SSA graphs. When Budget
  // reaches 0, further unmemoized queries conservatively return false
  // (non-uniform).
  unsigned Budget = kMaxUniformityQueryValues;

  // Records Uniform in Memo for V and returns Uniform.
  bool recordUniformity(const Value *V, bool Uniform);

  // Returns true if every operand of U is subgroup-uniform.
  bool areAllOperandsUniform(const User *U);

  // Returns true if CI produces a subgroup-uniform value.
  bool isCallUniform(const CallInst *CI);

  // Returns true if EEI produces a subgroup-uniform element.
  bool isExtractElementUniform(const ExtractElementInst *EEI);

  // Returns true if LI loads a subgroup-uniform value.
  bool isLoadUniform(const LoadInst *LI);

  // Returns true if PN has subgroup-uniform incoming values and
  // subgroup-uniform controlling branches.
  bool isPhiUniform(const PHINode *PN);

  // Conservatively returns true if V is subgroup-uniform within the remaining
  // Budget.
  bool isValueUniform(const Value *V);
};

bool SubgroupUniformChecker::recordUniformity(const Value *V, bool Uniform) {
  Memo[V] = Uniform ? UniformityState::kUniform : UniformityState::kNonUniform;
  return Uniform;
}

bool SubgroupUniformChecker::areAllOperandsUniform(const User *U) {
  Memo[U] = UniformityState::kInProgress;
  for (const Value *Op : U->operands()) {
    if (!isValueUniform(Op)) {
      return recordUniformity(U, false);
    }
  }
  return recordUniformity(U, true);
}

bool SubgroupUniformChecker::isCallUniform(const CallInst *CI) {
  const Function *Callee = CI->getCalledFunction();
  if (!Callee) {
    return recordUniformity(CI, false);
  }
  auto BT = Builtins::Lookup(const_cast<Function *>(Callee)).getType();
  if (BT == Builtins::kGetLocalId || BT == Builtins::kGetGlobalId) {
    return recordUniformity(CI, isUniformLocalOrGlobalIdCall(CI, UniformDims));
  }
  bool Allowed = SubgroupUniformityInfo::isUniformSubgroupBuiltin(BT) ||
                 SubgroupUniformityInfo::isPureValueOpenCLBuiltin(BT, CI) ||
                 (isa<IntrinsicInst>(CI) && CI->doesNotAccessMemory() &&
                  !CI->isConvergent());
  if (!Allowed) {
    return recordUniformity(CI, false);
  }
  Memo[CI] = UniformityState::kInProgress;
  for (const Value *Arg : CI->args()) {
    if (!isValueUniform(Arg)) {
      return recordUniformity(CI, false);
    }
  }
  return recordUniformity(CI, true);
}

bool SubgroupUniformChecker::isExtractElementUniform(
    const ExtractElementInst *EEI) {
  if (auto IdUniform = isUniformInvocationIdExtract(EEI, M, UniformDims)) {
    return recordUniformity(EEI, *IdUniform);
  }
  Memo[EEI] = UniformityState::kInProgress;
  return recordUniformity(EEI, isValueUniform(EEI->getVectorOperand()) &&
                                   isValueUniform(EEI->getIndexOperand()));
}

bool SubgroupUniformChecker::isLoadUniform(const LoadInst *LI) {
  if (!LI->isSimple()) {
    return recordUniformity(LI, false);
  }
  if (isUniformInvocationIdLoad(LI, M, UniformDims)) {
    return recordUniformity(LI, true);
  }
  if (!isUniformLoadAddressSpace(LI->getPointerAddressSpace())) {
    return recordUniformity(LI, false);
  }
  Memo[LI] = UniformityState::kInProgress;
  return recordUniformity(LI, isValueUniform(LI->getPointerOperand()));
}

bool SubgroupUniformChecker::isPhiUniform(const PHINode *PN) {
  Memo[PN] = UniformityState::kInProgress;
  for (unsigned i = 0; i < PN->getNumIncomingValues(); ++i) {
    if (!isValueUniform(PN->getIncomingValue(i))) {
      return recordUniformity(PN, false);
    }
  }
  bool Uniform = isPhiControlFlowUniformImpl(
      PN, DT, PDT, [&](const Value *Cond) { return isValueUniform(Cond); });
  return recordUniformity(PN, Uniform);
}

bool SubgroupUniformChecker::isValueUniform(const Value *V) {
  if (auto It = Memo.find(V); It != Memo.end()) {
    return It->second != UniformityState::kNonUniform;
  }
  if (Budget == 0) {
    return false;
  }
  --Budget;

  if (const auto *GV = dyn_cast<GlobalVariable>(V)) {
    return recordUniformity(V, isUniformGlobalVar(GV));
  }
  if ((isa<ConstantData>(V) && !isa<UndefValue>(V)) || isa<Function>(V)) {
    return recordUniformity(V, true);
  }
  if (const auto *CE = dyn_cast<ConstantExpr>(V)) {
    return areAllOperandsUniform(CE);
  }
  if (const auto *Arg = dyn_cast<Argument>(V)) {
    bool Uniform = Arg->getParent() && Arg->getParent()->getCallingConv() ==
                                           CallingConv::SPIR_KERNEL;
    return recordUniformity(V, Uniform);
  }
  if (const auto *CI = dyn_cast<CallInst>(V)) {
    return isCallUniform(CI);
  }
  if (const auto *EEI = dyn_cast<ExtractElementInst>(V)) {
    return isExtractElementUniform(EEI);
  }
  if (const auto *LI = dyn_cast<LoadInst>(V)) {
    return isLoadUniform(LI);
  }
  if (const auto *PN = dyn_cast<PHINode>(V)) {
    return isPhiUniform(PN);
  }
  if (isa<BinaryOperator>(V) || isa<CastInst>(V) || isa<GetElementPtrInst>(V) ||
      isa<SelectInst>(V) || isa<FreezeInst>(V) || isa<ExtractValueInst>(V) ||
      isa<CmpInst>(V)) {
    return areAllOperandsUniform(cast<Instruction>(V));
  }
  return recordUniformity(V, false);
}

} // namespace

namespace clspv {

SubgroupUniformityInfo::SubgroupUniformityInfo(const Function &F,
                                               const DominatorTree &DT,
                                               const PostDominatorTree &PDT,
                                               bool UsePacked32Layout)
    : F(&F), DT(&DT), PDT(&PDT),
      UniformDims(computeUniformInvocationIdDims(&F, UsePacked32Layout)) {}

bool SubgroupUniformityInfo::invalidate(
    Function &F, const PreservedAnalyses &PA,
    FunctionAnalysisManager::Invalidator &Inv) {
  auto PAC = PA.getChecker<SubgroupUniformityAnalysis>();
  return !(PAC.preserved() || PAC.preservedSet<AllAnalysesOn<Function>>()) ||
         Inv.invalidate<DominatorTreeAnalysis>(F, PA) ||
         Inv.invalidate<PostDominatorTreeAnalysis>(F, PA);
}

bool SubgroupUniformityInfo::isUniform(const Value *V) const {
  if (!F || !DT || !PDT || !V) {
    return false;
  }
  SubgroupUniformChecker Checker{*F->getParent(), UniformDims, *DT, *PDT};
  return Checker.isValueUniform(V);
}

bool SubgroupUniformityInfo::isTerminatorUniform(
    const Instruction *Term) const {
  if (!F || !DT || !PDT || !Term) {
    return false;
  }
  return isTerminatorSubgroupUniform(
      Term, [&](const Value *Cond) { return isUniform(Cond); });
}

bool SubgroupUniformityInfo::isPhiControlFlowUniform(const PHINode *PN) const {
  if (!F || !DT || !PDT || !PN) {
    return false;
  }
  SubgroupUniformChecker Checker{*F->getParent(), UniformDims, *DT, *PDT};
  return isPhiControlFlowUniformImpl(PN, *DT, *PDT, [&](const Value *Cond) {
    return Checker.isValueUniform(Cond);
  });
}

bool SubgroupUniformityInfo::isControlFlowUniform(
    const BasicBlock *FromBB, const BasicBlock *ToBB) const {
  if (!F || !DT || !PDT || !FromBB || !ToBB) {
    return false;
  }
  SubgroupUniformChecker Checker{*F->getParent(), UniformDims, *DT, *PDT};
  return isControlFlowUniformImpl(
      FromBB, ToBB, *DT, *PDT,
      [&](const Value *Cond) { return Checker.isValueUniform(Cond); });
}

void SubgroupUniformityInfo::print(raw_ostream &OS) const {
  if (!F || F->isDeclaration()) {
    return;
  }
  OS << "SubgroupUniformityInfo for function '" << F->getName() << "':\n";
  OS << "  Uniform invocation-ID dims: x=" << (UniformDims.Dim[0] ? 1 : 0)
     << " y=" << (UniformDims.Dim[1] ? 1 : 0)
     << " z=" << (UniformDims.Dim[2] ? 1 : 0) << "\n";
  if (!F->arg_empty()) {
    OS << "  Arguments:\n";
    for (const Argument &Arg : F->args()) {
      OS << "    " << (isUniform(&Arg) ? "[UNIFORM] " : "[DIVERGENT] ") << Arg
         << "\n";
    }
  }
  const BasicBlock &EntryBB = F->getEntryBlock();
  for (const BasicBlock &BB : *F) {
    OS << "  BB ";
    BB.printAsOperand(OS, false);
    OS << (isControlFlowUniform(&EntryBB, &BB) ? " [UNIFORM_CF]:\n"
                                               : " [DIVERGENT_CF]:\n");
    for (const Instruction &I : BB) {
      if (!I.getType()->isVoidTy()) {
        OS << "    " << (isUniform(&I) ? "[UNIFORM]" : "[DIVERGENT]");
        if (const auto *PN = dyn_cast<PHINode>(&I)) {
          OS << (isPhiControlFlowUniform(PN) ? " [PHI_CF_UNIFORM]"
                                             : " [PHI_CF_DIVERGENT]");
        }
        OS << I << "\n";
      } else if (I.isTerminator()) {
        OS << "    "
           << (isTerminatorUniform(&I) ? "[TERM_UNIFORM]" : "[TERM_DIVERGENT]")
           << I << "\n";
      }
    }
  }
}

bool SubgroupUniformityInfo::isUniformSubgroupBuiltin(
    Builtins::BuiltinType BT) {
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

bool SubgroupUniformityInfo::isPureValueOpenCLBuiltin(Builtins::BuiltinType BT,
                                                      const CallInst *CI) {
  // Clang marks OpenCL C calls convergent by default, so purity is classified
  // by builtin category (all builtins in these categories without pointer
  // arguments are lane-independent value operations).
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

AnalysisKey SubgroupUniformityAnalysis::Key;

SubgroupUniformityInfo
SubgroupUniformityAnalysis::run(Function &F, FunctionAnalysisManager &FAM) {
  const auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  const auto &PDT = FAM.getResult<PostDominatorTreeAnalysis>(F);
  bool UsePacked32Layout = clspv::Option::CoopMatLayout() ==
                           clspv::Option::CoopMatLayoutMode::Packed32RowACColB;
  return SubgroupUniformityInfo(F, DT, PDT, UsePacked32Layout);
}

PreservedAnalyses
SubgroupUniformityPrinterPass::run(Function &F, FunctionAnalysisManager &FAM) {
  FAM.getResult<SubgroupUniformityAnalysis>(F).print(OS);
  return PreservedAnalyses::all();
}

} // namespace clspv
