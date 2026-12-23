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

#include "LowerConstantPointerSelectsPass.h"

#include "BitcastUtils.h"
#include "NormalizeGlobalVariable.h"

#include <numeric>
#include <optional>

#include "llvm/ADT/APInt.h"
#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/InstSimplifyFolder.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/DataLayout.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/GetElementPtrTypeIterator.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Operator.h"
#include "llvm/IR/ValueHandle.h"
#include "llvm/Support/MathExtras.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"
#include "llvm/Transforms/Utils/Cloning.h"
#include "llvm/Transforms/Utils/Local.h"

#include "clspv/AddressSpace.h"
#include "clspv/Option.h"

#define DEBUG_TYPE "lower-constant-pointer-selects"

using namespace llvm;

namespace {

bool isConstantPtrType(const Type *Ty) {
  return Ty && Ty->isPointerTy() &&
         Ty->getPointerAddressSpace() == clspv::AddressSpace::Constant;
}

bool isConstantPtr(const Value *V) {
  return V && isConstantPtrType(V->getType());
}

struct ProvenanceCache {
  DenseMap<const Value *, bool> GlobalCache;
  DenseMap<std::pair<const Value *, const CallBase *>, bool> CtxCache;

  bool isRehomedPrivate(const Value *V, const CallBase *CallContext = nullptr) {
    if (!CallContext) {
      return clspv::IsRehomedPrivatePointer(V, nullptr, &GlobalCache);
    }
    auto Key = std::make_pair(V, CallContext);
    auto It = CtxCache.find(Key);
    if (It != CtxCache.end()) {
      return It->second;
    }
    bool Res = clspv::IsRehomedPrivatePointer(V, CallContext, &GlobalCache);
    CtxCache.try_emplace(Key, Res);
    return Res;
  }

  void clear() {
    GlobalCache.clear();
    CtxCache.clear();
  }
};

template <typename PredFn> bool anyAncestorMatch(Value *Root, PredFn &&Pred) {
  SmallVector<Value *, 16> Worklist{Root};
  SmallPtrSet<const Value *, 32> Visited;
  while (!Worklist.empty()) {
    Value *Cur = Worklist.pop_back_val();
    if (!Cur || !Visited.insert(Cur).second) {
      continue;
    }
    if (Pred(Cur)) {
      return true;
    }
    if (auto *GEP = dyn_cast<GEPOperator>(Cur)) {
      Worklist.push_back(GEP->getPointerOperand());
    } else if (auto *Sel = dyn_cast<SelectInst>(Cur)) {
      Worklist.push_back(Sel->getTrueValue());
      Worklist.push_back(Sel->getFalseValue());
    } else if (auto *Phi = dyn_cast<PHINode>(Cur)) {
      for (Value *Inc : Phi->incoming_values()) {
        Worklist.push_back(Inc);
      }
    }
  }
  return false;
}

bool needsLowering(Instruction *I, ProvenanceCache &Cache,
                   const CallBase *CallContext = nullptr) {
  if (!isConstantPtr(I) || (!isa<SelectInst>(I) && !isa<PHINode>(I))) {
    return false;
  }
  if (clspv::Option::ConstantArgsInUniformBuffer()) {
    return true;
  }
  return !clspv::Option::ModuleConstantsInStorageBuffer() &&
         Cache.isRehomedPrivate(I, CallContext);
}

bool derivesFromIncompatible(Value *V, ProvenanceCache &Cache,
                             const CallBase *CallContext = nullptr) {
  return anyAncestorMatch(V, [&](Value *Cur) {
    auto *I = dyn_cast<Instruction>(Cur);
    return I && needsLowering(I, Cache, CallContext);
  });
}

bool feedsIncompatibleSelectOrPhi(Value *V, ProvenanceCache &Cache,
                                  bool PhiOnly = false) {
  SmallVector<Value *, 8> Worklist{V};
  SmallPtrSet<const Value *, 16> Visited;
  while (!Worklist.empty()) {
    Value *Cur = Worklist.pop_back_val();
    if (!Visited.insert(Cur).second) {
      continue;
    }
    for (User *U : Cur->users()) {
      auto *UI = dyn_cast<Instruction>(U);
      if (!UI) {
        continue;
      }
      if (needsLowering(UI, Cache) && (!PhiOnly || isa<PHINode>(UI))) {
        return true;
      }
      if (isa<GetElementPtrInst>(UI) || isa<SelectInst>(UI) ||
          isa<PHINode>(UI)) {
        Worklist.push_back(UI);
      }
    }
  }
  return false;
}

bool calleeArgNeedsInlining(CallInst *CI, unsigned Idx,
                            ProvenanceCache &Cache) {
  Function *Callee = CI->getCalledFunction();
  if (Idx >= Callee->arg_size()) {
    return false;
  }
  if (!clspv::Option::ConstantArgsInUniformBuffer() &&
      !Cache.isRehomedPrivate(CI->getArgOperand(Idx))) {
    return false;
  }
  Argument *Param = Callee->getArg(Idx);
  for (BasicBlock &BB : *Callee) {
    for (Instruction &I : BB) {
      if (isConstantPtr(&I) && (isa<SelectInst>(&I) || isa<PHINode>(&I)) &&
          anyAncestorMatch(&I, [&](Value *X) { return X == Param; })) {
        return true;
      }
    }
  }
  return false;
}

bool isRecursiveFunction(const Function *Target) {
  SmallVector<const Function *, 8> Worklist;
  SmallPtrSet<const Function *, 16> Visited;
  auto enqueueCallees = [&](const Function *F) {
    for (const BasicBlock &BB : *F) {
      for (const Instruction &I : BB) {
        if (const auto *CB = dyn_cast<CallBase>(&I)) {
          const Function *Callee = CB->getCalledFunction();
          if (Callee && !Callee->isDeclaration() &&
              Visited.insert(Callee).second) {
            Worklist.push_back(Callee);
          }
        }
      }
    }
  };
  enqueueCallees(Target);
  while (!Worklist.empty()) {
    const Function *Cur = Worklist.pop_back_val();
    if (Cur == Target) {
      return true;
    }
    enqueueCallees(Cur);
  }
  return false;
}

bool inlineRequiredCalls(Module &M) {
  bool AnyChanged = false;
  SmallPtrSet<Function *, 8> InlinedCallees;
  ProvenanceCache Cache;
  bool Changed = true;
  while (Changed) {
    Changed = false;
    Cache.clear();
    SmallVector<CallInst *, 16> Calls;
    for (Function &F : M) {
      if (F.isDeclaration()) {
        continue;
      }
      for (BasicBlock &BB : F) {
        for (Instruction &I : BB) {
          auto *CI = dyn_cast<CallInst>(&I);
          Function *Callee = CI ? CI->getCalledFunction() : nullptr;
          if (!Callee || Callee->isDeclaration()) {
            continue;
          }
          bool Inline = false;
          if (isConstantPtrType(Callee->getReturnType())) {
            const bool ReturnsIncompatiblePtr =
                clspv::Option::ConstantArgsInUniformBuffer() ||
                Cache.isRehomedPrivate(CI);
            Inline = feedsIncompatibleSelectOrPhi(
                CI, Cache, /*PhiOnly=*/!ReturnsIncompatiblePtr);
            unsigned NumReturns = 0;
            for (BasicBlock &CBB : *Callee) {
              if (auto *RI = dyn_cast<ReturnInst>(CBB.getTerminator())) {
                ++NumReturns;
                if (!Inline) {
                  Inline =
                      derivesFromIncompatible(RI->getReturnValue(), Cache, CI);
                }
              }
            }
            if (!Inline && ReturnsIncompatiblePtr && NumReturns > 1) {
              Inline = true;
            }
          }
          for (unsigned i = 0; !Inline && i < CI->arg_size(); ++i) {
            if (isConstantPtr(CI->getArgOperand(i))) {
              Inline = derivesFromIncompatible(CI->getArgOperand(i), Cache) ||
                       calleeArgNeedsInlining(CI, i, Cache);
            }
          }
          if (Inline && !isRecursiveFunction(Callee)) {
            Calls.push_back(CI);
          }
        }
      }
    }
    for (CallInst *CI : Calls) {
      Function *Callee = CI->getCalledFunction();
      InlineFunctionInfo IFI;
      if (InlineFunction(*CI, IFI, false, nullptr, false).isSuccess()) {
        InlinedCallees.insert(Callee);
        Changed = true;
        AnyChanged = true;
      }
    }
  }

  // Clean up non-kernel callees rendered dead by inlining above so they are
  // not needlessly processed below.
  bool Erased = true;
  while (Erased) {
    Erased = false;
    SmallVector<Function *, 8> DeadFuncs;
    for (Function *F : InlinedCallees) {
      if (F->getCallingConv() == CallingConv::SPIR_KERNEL) {
        continue;
      }
      F->removeDeadConstantUsers();
      if (F->use_empty()) {
        DeadFuncs.push_back(F);
      }
    }
    for (Function *F : DeadFuncs) {
      InlinedCallees.erase(F);
      F->eraseFromParent();
      Erased = true;
    }
  }

  return AnyChanged;
}

bool isSupportedConsumer(Instruction *C,
                         const SmallPtrSetImpl<const Value *> &FwdSet) {
  if (auto *LI = dyn_cast<LoadInst>(C)) {
    return FwdSet.count(LI->getPointerOperand()) &&
           !LI->getType()->isPointerTy();
  }
  if (auto *MTI = dyn_cast<MemTransferInst>(C)) {
    return FwdSet.count(MTI->getRawSource()) &&
           !FwdSet.count(MTI->getRawDest());
  }
  return false;
}

bool isCyclicPhi(PHINode *Phi) {
  for (Value *Inc : Phi->incoming_values()) {
    if (anyAncestorMatch(Inc, [Phi](Value *V) { return V == Phi; })) {
      return true;
    }
  }
  return false;
}

bool hasOnlySupportedConsumers(Instruction *Root) {
  if (auto *RootPhi = dyn_cast<PHINode>(Root)) {
    if (isCyclicPhi(RootPhi)) {
      return false;
    }
  }
  SmallPtrSet<const Value *, 32> FwdSet{Root};
  SmallVector<Instruction *, 16> Worklist{Root};
  while (!Worklist.empty()) {
    Instruction *Cur = Worklist.pop_back_val();
    for (User *U : Cur->users()) {
      auto *UI = dyn_cast<Instruction>(U);
      if (!UI) {
        return false;
      }
      if (auto *P = dyn_cast<PHINode>(UI)) {
        if (isCyclicPhi(P)) {
          return false;
        }
        if (FwdSet.insert(UI).second) {
          Worklist.push_back(UI);
        }
      } else if (isa<GetElementPtrInst>(UI) || isa<SelectInst>(UI)) {
        if (FwdSet.insert(UI).second) {
          Worklist.push_back(UI);
        }
      } else if (!isSupportedConsumer(UI, FwdSet)) {
        return false;
      }
    }
  }
  return true;
}

bool dominatesMerge(const Value *V, const BasicBlock *MergeBB,
                    const DominatorTree &DT) {
  const auto *I = dyn_cast<Instruction>(V);
  return !I ||
         (I->getParent() != MergeBB && DT.dominates(I->getParent(), MergeBB));
}

enum class MatState : uint8_t { Visiting, Materializable, NotMaterializable };

bool canMaterializeAtMerge(Value *V, const BasicBlock *MergeBB,
                           const DominatorTree &DT,
                           DenseMap<const Value *, MatState> &State) {
  if (dominatesMerge(V, MergeBB, DT)) {
    return true;
  }
  auto [It, Inserted] = State.try_emplace(V, MatState::Visiting);
  if (!Inserted) {
    return It->second == MatState::Materializable;
  }
  bool Ok = false;
  if (isa<IntToPtrInst>(V)) {
    Ok = true;
  } else if (auto *GEP = dyn_cast<GetElementPtrInst>(V)) {
    Ok = canMaterializeAtMerge(GEP->getPointerOperand(), MergeBB, DT, State);
  } else if (auto *Sel = dyn_cast<SelectInst>(V)) {
    Ok = canMaterializeAtMerge(Sel->getTrueValue(), MergeBB, DT, State) &&
         canMaterializeAtMerge(Sel->getFalseValue(), MergeBB, DT, State);
  }
  State[V] = Ok ? MatState::Materializable : MatState::NotMaterializable;
  return Ok;
}

Value *materializeAtMerge(Value *V, Value *UV, PHINode *Phi,
                          BasicBlock::iterator InsertPt,
                          const DominatorTree &DT,
                          DenseMap<Value *, Value *> &MatMap,
                          SmallVectorImpl<WeakTrackingVH> &Dead) {
  BasicBlock *MergeBB = Phi->getParent();
  if (dominatesMerge(V, MergeBB, DT)) {
    return V;
  }
  if (Value *Cached = MatMap.lookup(V)) {
    return Cached;
  }

  auto materializeScalar = [&](Value *Scalar) -> Value * {
    if (dominatesMerge(Scalar, MergeBB, DT)) {
      return Scalar;
    }
    if (Value *Cached = MatMap.lookup(Scalar)) {
      return Cached;
    }
    PHINode *ScalarPhi =
        PHINode::Create(Scalar->getType(), Phi->getNumIncomingValues(),
                        Scalar->getName() + ".phi", Phi->getIterator());
    Value *Zero = Constant::getNullValue(Scalar->getType());
    for (unsigned i = 0; i < Phi->getNumIncomingValues(); ++i) {
      ScalarPhi->addIncoming(Phi->getIncomingValue(i) == UV ? Scalar : Zero,
                             Phi->getIncomingBlock(i));
    }
    return MatMap[Scalar] = ScalarPhi;
  };

  if (auto *ITP = dyn_cast<IntToPtrInst>(V)) {
    // PhysicalStorageBuffers pointer args can have their inttoptr sunk into
    // a predecessor branch; sink it into MergeBB with a scalar address PHI.
    Value *Addr = materializeScalar(ITP->getOperand(0));
    auto *NewITP = CastInst::Create(Instruction::IntToPtr, Addr, ITP->getType(),
                                    ITP->getName() + ".sink", InsertPt);
    NewITP->copyMetadata(*ITP);
    Dead.push_back(ITP);
    return MatMap[V] = NewITP;
  }

  if (auto *Sel = dyn_cast<SelectInst>(V)) {
    Value *Cond = materializeScalar(Sel->getCondition());
    Value *TV = materializeAtMerge(Sel->getTrueValue(), UV, Phi, InsertPt, DT,
                                   MatMap, Dead);
    Value *FV = materializeAtMerge(Sel->getFalseValue(), UV, Phi, InsertPt, DT,
                                   MatMap, Dead);
    auto *NewSel =
        SelectInst::Create(Cond, TV, FV, Sel->getName() + ".sink", InsertPt);
    Dead.push_back(Sel);
    return MatMap[V] = NewSel;
  }

  auto *GEP = cast<GetElementPtrInst>(V);
  Value *Base = materializeAtMerge(GEP->getPointerOperand(), UV, Phi, InsertPt,
                                   DT, MatMap, Dead);
  SmallVector<Value *, 4> Idxs;
  for (Value *Idx : GEP->indices()) {
    Idxs.push_back(materializeScalar(Idx));
  }
  auto *NewGEP =
      GetElementPtrInst::Create(GEP->getSourceElementType(), Base, Idxs,
                                GEP->getName() + ".sink", InsertPt);
  Dead.push_back(GEP);
  return MatMap[V] = NewGEP;
}

bool convertAcyclicPhi(PHINode *Phi, const DominatorTree &DT) {
  if (!hasOnlySupportedConsumers(Phi)) {
    return false;
  }

  BasicBlock *MergeBB = Phi->getParent();
  SmallVector<Value *, 4> UniqueVals;
  DenseMap<Value *, unsigned> ValToIdx;
  for (Value *Inc : Phi->incoming_values()) {
    DenseMap<const Value *, MatState> State;
    if (!canMaterializeAtMerge(Inc, MergeBB, DT, State)) {
      return false;
    }
    auto [It, Inserted] = ValToIdx.try_emplace(Inc, UniqueVals.size());
    if (Inserted) {
      UniqueVals.push_back(Inc);
    }
  }
  if (UniqueVals.empty()) {
    return false;
  }

  BasicBlock::iterator InsertPt = MergeBB->getFirstNonPHIIt();
  SmallVector<WeakTrackingVH, 8> Dead;
  SmallVector<Value *, 4> MatVals;
  for (Value *UV : UniqueVals) {
    DenseMap<Value *, Value *> MatMap;
    MatVals.push_back(
        materializeAtMerge(UV, UV, Phi, InsertPt, DT, MatMap, Dead));
  }

  Value *Res = MatVals[0];
  LLVMContext &Ctx = MergeBB->getContext();
  if (UniqueVals.size() == 2) {
    PHINode *CondPhi =
        PHINode::Create(Type::getInt1Ty(Ctx), Phi->getNumIncomingValues(),
                        Phi->getName() + ".cond", Phi->getIterator());
    for (unsigned i = 0; i < Phi->getNumIncomingValues(); ++i) {
      CondPhi->addIncoming(
          ConstantInt::getBool(Ctx, Phi->getIncomingValue(i) == UniqueVals[0]),
          Phi->getIncomingBlock(i));
    }
    Res = SelectInst::Create(CondPhi, MatVals[0], MatVals[1],
                             Phi->getName() + ".sel", InsertPt);
  } else if (UniqueVals.size() > 2) {
    Type *TagTy = Type::getInt32Ty(Ctx);
    PHINode *TagPhi =
        PHINode::Create(TagTy, Phi->getNumIncomingValues(),
                        Phi->getName() + ".tag", Phi->getIterator());
    for (unsigned i = 0; i < Phi->getNumIncomingValues(); ++i) {
      TagPhi->addIncoming(
          ConstantInt::get(TagTy, ValToIdx[Phi->getIncomingValue(i)]),
          Phi->getIncomingBlock(i));
    }
    for (unsigned k = 1; k < MatVals.size(); ++k) {
      auto *Cmp =
          new ICmpInst(InsertPt, ICmpInst::ICMP_EQ, TagPhi,
                       ConstantInt::get(TagTy, k), Phi->getName() + ".cmp");
      Res = SelectInst::Create(Cmp, MatVals[k], Res, Phi->getName() + ".sel",
                               InsertPt);
    }
  }

  Phi->replaceAllUsesWith(Res);
  Phi->eraseFromParent();
  RecursivelyDeleteTriviallyDeadInstructionsPermissive(Dead);
  return true;
}

bool isNullOrUndefPtr(const Value *V) {
  while (V) {
    V = getUnderlyingObject(V, /*MaxLookup=*/0);
    if (isa<ConstantPointerNull>(V) || isa<UndefValue>(V)) {
      return true;
    }
    if (const auto *S = dyn_cast<SelectInst>(V)) {
      if (const auto *CI = dyn_cast<ConstantInt>(S->getCondition())) {
        V = CI->isOne() ? S->getTrueValue() : S->getFalseValue();
        continue;
      }
      if (S->getTrueValue() == S->getFalseValue()) {
        V = S->getTrueValue();
        continue;
      }
    }
    break;
  }
  return false;
}

Value *resolveTrivialSelect(SelectInst *S) {
  Value *Cond = S->getCondition();
  Value *TV = S->getTrueValue();
  Value *FV = S->getFalseValue();
  if (auto *CI = dyn_cast<ConstantInt>(Cond)) {
    return CI->isOne() ? TV : FV;
  }
  if (isa<UndefValue>(Cond)) {
    return isNullOrUndefPtr(TV) ? FV : TV;
  }
  if (TV == FV) {
    return TV;
  }
  return nullptr;
}

struct GepOffsetTerm {
  Value *Idx;
  APInt ElemStep;
};

struct GepElemOffset {
  Type *ElemTy = nullptr;
  APInt ConstElemOff;
  SmallVector<GepOffsetTerm, 2> DynamicTerms;
};

Type *stripArrayTypes(Type *Ty) {
  while (auto *ArrTy = dyn_cast_or_null<ArrayType>(Ty)) {
    Ty = ArrTy->getArrayElementType();
  }
  return Ty;
}

// Collect |G|'s byte offset using GEPOperator::collectOffset after checking
// that every step is sequential, integer-indexed, sized, and not a sub-byte
// vector element. Struct-member GEPs are intentionally excluded so struct field
// indices remain compile-time constants for SPIR-V.
bool collectSequentialGepBytes(GetElementPtrInst *G, const DataLayout &DL,
                               unsigned IdxBits,
                               SmallMapVector<Value *, APInt, 4> &VarOffsets,
                               APInt &ConstBytes) {
  if (G->getNumIndices() == 0) {
    return false;
  }
  for (gep_type_iterator GTI = gep_type_begin(G), GTE = gep_type_end(G);
       GTI != GTE; ++GTI) {
    if (!GTI.isSequential() || !GTI.getOperand()->getType()->isIntegerTy()) {
      return false;
    }
    Type *IndexedTy = GTI.getIndexedType();
    if (!IndexedTy->isSized() ||
        (GTI.isVector() && !DL.typeSizeEqualsStoreSize(IndexedTy))) {
      return false;
    }
  }
  ConstBytes = APInt(IdxBits, 0);
  return G->collectOffset(DL, IdxBits, VarOffsets, ConstBytes);
}

// Express |G|'s sequential byte offset as an exact element count of
// |ExpectedElemTy| (or |G->getResultElementType()| stripped of outer arrays if
// null). Returns std::nullopt if any offset term is not an exact multiple of
// the element allocation size.
std::optional<GepElemOffset> analyzeGepOffset(GetElementPtrInst *G,
                                              const DataLayout &DL,
                                              unsigned IdxBits,
                                              Type *ExpectedElemTy) {
  SmallMapVector<Value *, APInt, 4> VarOffsets;
  APInt ConstBytes(IdxBits, 0);
  if (!collectSequentialGepBytes(G, DL, IdxBits, VarOffsets, ConstBytes)) {
    return std::nullopt;
  }
  Type *ElemTy = ExpectedElemTy ? ExpectedElemTy
                                : stripArrayTypes(G->getResultElementType());
  if (!ElemTy || !ElemTy->isSized()) {
    return std::nullopt;
  }
  TypeSize ElemSizeTS = DL.getTypeAllocSize(ElemTy);
  if (ElemSizeTS.isScalable() || ElemSizeTS.getFixedValue() == 0) {
    return std::nullopt;
  }
  uint64_t ElemSize = ElemSizeTS.getFixedValue();
  if (!isUIntN(IdxBits, ElemSize)) {
    return std::nullopt;
  }
  APInt ElemSizeAP(IdxBits, ElemSize);
  if (ElemSizeAP.isNegative()) {
    return std::nullopt;
  }

  APInt ConstQuot, ConstRem;
  APInt::sdivrem(ConstBytes, ElemSizeAP, ConstQuot, ConstRem);
  if (!ConstRem.isZero()) {
    return std::nullopt;
  }

  SmallVector<GepOffsetTerm, 2> DynamicTerms;
  for (const auto &[Var, VarBytes] : VarOffsets) {
    if (VarBytes.isZero()) {
      continue;
    }
    APInt VarQuot, VarRem;
    APInt::udivrem(VarBytes, ElemSizeAP, VarQuot, VarRem);
    if (!VarRem.isZero()) {
      return std::nullopt;
    }
    DynamicTerms.push_back({Var, std::move(VarQuot)});
  }

  GepElemOffset Res;
  Res.ElemTy = ElemTy;
  Res.ConstElemOff = std::move(ConstQuot);
  Res.DynamicTerms = std::move(DynamicTerms);
  return Res;
}

const Value *stripNonGepPointerCasts(const Value *V) {
  while (V) {
    if (const auto *OP = dyn_cast<Operator>(V)) {
      if (OP->getOpcode() == Instruction::BitCast ||
          OP->getOpcode() == Instruction::AddrSpaceCast) {
        V = OP->getOperand(0);
        continue;
      }
    }
    if (const auto *II = dyn_cast<IntrinsicInst>(V)) {
      if (II->getIntrinsicID() == Intrinsic::launder_invariant_group) {
        V = II->getOperand(0);
        continue;
      }
    }
    break;
  }
  return V;
}

// Return true if emitting a dynamic single-index GEP of element type |ElemTy|
// off |Base| would be unsafe for a Private GlobalVariable leaf. Allows dynamic
// offsetting into array GlobalVariables (exact element type for struct arrays,
// or any non-struct element type for non-struct arrays) and array members of
// struct globals when |ElemTy| matches the array's direct element type; rejects
// non-array globals, non-array struct-field bases, and mismatched struct types.
bool leafForbidsDynamicOffset(const Value *Base, Type *ElemTy) {
  if (!isa<GlobalVariable>(getUnderlyingObject(Base, /*MaxLookup=*/0))) {
    return false;
  }
  const Value *Cur = stripNonGepPointerCasts(Base);
  while (Cur) {
    if (const auto *GV = dyn_cast<GlobalVariable>(Cur)) {
      Type *ObjTy = GV->getValueType();
      if (!isa<ArrayType>(ObjTy)) {
        return true;
      }
      Type *InnerTy = ObjTy;
      while (auto *ArrTy = dyn_cast<ArrayType>(InnerTy)) {
        InnerTy = ArrTy->getArrayElementType();
        if (ElemTy == InnerTy) {
          return false;
        }
      }
      return InnerTy->isStructTy() || ElemTy->isStructTy();
    }
    const auto *G = dyn_cast<GEPOperator>(Cur);
    if (!G) {
      return true;
    }
    if (G->getNumIndices() == 0) {
      Cur = stripNonGepPointerCasts(G->getPointerOperand());
      continue;
    }
    if (G->getNumIndices() == 1) {
      if (G->getSourceElementType() != ElemTy) {
        return true;
      }
      Cur = stripNonGepPointerCasts(G->getPointerOperand());
      continue;
    }
    const auto *FirstIdx = dyn_cast<ConstantInt>(G->getOperand(1));
    if ((!FirstIdx || !FirstIdx->isZero()) &&
        leafForbidsDynamicOffset(G->getPointerOperand(),
                                 G->getSourceElementType())) {
      return true;
    }
    Type *ResTy = G->getResultElementType();
    if (auto *ArrTy = dyn_cast<ArrayType>(ResTy)) {
      if (ElemTy == ArrTy->getArrayElementType()) {
        return false;
      }
    }
    SmallVector<Value *, 4> ParentIdxs(G->indices());
    ParentIdxs.pop_back();
    Type *ParentTy = GetElementPtrInst::getIndexedType(
        G->getSourceElementType(), ParentIdxs);
    if (auto *ArrTy = dyn_cast<ArrayType>(ParentTy)) {
      if (ElemTy == ArrTy->getArrayElementType()) {
        return false;
      }
    }
    return true;
  }
  return true;
}

struct SelectDag {
  SmallVector<Instruction *, 16> Order;
  SmallVector<Value *, 8> Leaves;
  SmallVector<bool, 8> LeafHasOffset;
  Type *ElemTy = nullptr;
  Type *TagTy = nullptr;
  Value *FinalTag = nullptr;
  Value *FinalOff = nullptr;

  bool hasNonZeroOffset(unsigned LeafIdx) const {
    if (!LeafHasOffset[LeafIdx] || !FinalOff) {
      return false;
    }
    auto *CZ = dyn_cast<ConstantInt>(FinalOff);
    return !CZ || !CZ->isZero();
  }
};

struct DagBuildState {
  SelectInst *RootSel;
  ProvenanceCache &Cache;
  const DataLayout &DL;
  Type *IdxTy;
  unsigned IdxBits;
  bool AllowGeps;
  SelectDag Dag;
  SmallPtrSet<const Instruction *, 16> DagSelects;
  DenseMap<const Instruction *, GepElemOffset> DagGeps;
  DenseMap<Value *, Value *> Resolved;
  SmallPtrSet<const Value *, 32> Visited;
  DenseMap<Value *, unsigned> LeafToIdx;

  DagBuildState(SelectInst *Sel, ProvenanceCache &C, const DataLayout &Layout,
                bool AllowGeps = true)
      : RootSel(Sel), Cache(C), DL(Layout),
        IdxTy(Layout.getIndexType(Sel->getType())),
        IdxBits(IdxTy->getIntegerBitWidth()), AllowGeps(AllowGeps) {}

  void reset(bool AllowGepsFlag) {
    AllowGeps = AllowGepsFlag;
    Dag = SelectDag{};
    DagSelects.clear();
    DagGeps.clear();
    Resolved.clear();
    Visited.clear();
    LeafToIdx.clear();
  }
};

Value *resolveDagNode(Value *V, const DenseMap<Value *, Value *> &Resolved) {
  while (Value *Next = Resolved.lookup(V)) {
    V = Next;
  }
  return V;
}

bool reachesLoweringSelect(Value *V, const DagBuildState &State,
                           Type *FixedElemTy) {
  Value *Cur = V;
  while (Cur) {
    if (auto *G = dyn_cast<GetElementPtrInst>(Cur)) {
      if (G->getNumIndices() == 0) {
        Cur = G->getPointerOperand();
        continue;
      }
      if (FixedElemTy) {
        if (!analyzeGepOffset(G, State.DL, State.IdxBits, FixedElemTy)) {
          return false;
        }
      } else {
        SmallMapVector<Value *, APInt, 4> VarOffsets;
        APInt ConstBytes(State.IdxBits, 0);
        if (!collectSequentialGepBytes(G, State.DL, State.IdxBits, VarOffsets,
                                       ConstBytes)) {
          return false;
        }
      }
      Cur = G->getPointerOperand();
      continue;
    }
    if (auto *S = dyn_cast<SelectInst>(Cur)) {
      if (Value *Trivial = resolveTrivialSelect(S)) {
        Cur = Trivial;
        continue;
      }
      return S == State.RootSel || needsLowering(S, State.Cache);
    }
    return false;
  }
  return false;
}

// Pre-scan candidate sequential GEPs in the DAG rooted at |State.RootSel| and
// pick a visiting-order-independent common element type using the GCD of their
// element and byte-offset sizes.
Type *chooseDagElemType(const DagBuildState &State) {
  SmallPtrSet<const Value *, 32> Visited;
  SmallVector<Value *, 16> Worklist{State.RootSel};
  SmallVector<std::pair<Type *, uint64_t>, 4> Candidates;
  uint64_t CommonBytes = 0;

  while (!Worklist.empty()) {
    Value *V = Worklist.pop_back_val();
    if (!Visited.insert(V).second) {
      continue;
    }
    if (auto *G = dyn_cast<GetElementPtrInst>(V)) {
      Value *Base = G->getPointerOperand();
      if (G->getNumIndices() == 0) {
        if (reachesLoweringSelect(Base, State, /*FixedElemTy=*/nullptr)) {
          Worklist.push_back(Base);
        }
        continue;
      }
      SmallMapVector<Value *, APInt, 4> VarOffsets;
      APInt ConstBytes(State.IdxBits, 0);
      if (!collectSequentialGepBytes(G, State.DL, State.IdxBits, VarOffsets,
                                     ConstBytes) ||
          !reachesLoweringSelect(Base, State, /*FixedElemTy=*/nullptr)) {
        continue;
      }
      Worklist.push_back(Base);
      if (ConstBytes.isZero() && VarOffsets.empty()) {
        continue;
      }
      if (!ConstBytes.isZero()) {
        CommonBytes = std::gcd(CommonBytes, ConstBytes.abs().getZExtValue());
      }
      for (const auto &[Var, VarBytes] : VarOffsets) {
        if (!VarBytes.isZero()) {
          CommonBytes = std::gcd(CommonBytes, VarBytes.getZExtValue());
        }
      }
      if (Type *CandTy = stripArrayTypes(G->getResultElementType());
          CandTy && CandTy->isSized()) {
        TypeSize SizeTS = State.DL.getTypeAllocSize(CandTy);
        if (!SizeTS.isScalable() && SizeTS.getFixedValue() != 0) {
          uint64_t Size = SizeTS.getFixedValue();
          if (isUIntN(State.IdxBits, Size) &&
              !APInt(State.IdxBits, Size).isNegative()) {
            CommonBytes = std::gcd(CommonBytes, Size);
            Candidates.push_back({CandTy, Size});
          }
        }
      }
      continue;
    }
    if (auto *S = dyn_cast<SelectInst>(V)) {
      if (Value *Trivial = resolveTrivialSelect(S)) {
        Worklist.push_back(Trivial);
      } else if (S == State.RootSel || needsLowering(S, State.Cache)) {
        Worklist.push_back(S->getTrueValue());
        Worklist.push_back(S->getFalseValue());
      }
    }
  }

  if (CommonBytes == 0) {
    return nullptr;
  }
  Type *Match = nullptr;
  for (const auto &[CandTy, Size] : Candidates) {
    if (Size == CommonBytes) {
      if (CandTy->isStructTy()) {
        return CandTy;
      }
      if (!Match) {
        Match = CandTy;
      }
    }
  }
  if (Match) {
    return Match;
  }
  LLVMContext &Ctx = State.RootSel->getContext();
  if (CommonBytes == 1 || CommonBytes == 2 || CommonBytes == 4 ||
      CommonBytes == 8) {
    return Type::getIntNTy(Ctx, CommonBytes * 8);
  }
  return Type::getInt8Ty(Ctx);
}

void collectSelectDag(Value *V, DagBuildState &State) {
  if (!State.Visited.insert(V).second) {
    return;
  }
  if (auto *G = dyn_cast<GetElementPtrInst>(V)) {
    Value *Base = G->getPointerOperand();
    if (G->getNumIndices() == 0) {
      if (reachesLoweringSelect(Base, State, State.Dag.ElemTy)) {
        State.Resolved[G] = Base;
        collectSelectDag(Base, State);
        State.Dag.Order.push_back(G);
        return;
      }
    } else if (State.AllowGeps) {
      if (State.Dag.ElemTy) {
        if (auto Off = analyzeGepOffset(G, State.DL, State.IdxBits,
                                        State.Dag.ElemTy)) {
          if (reachesLoweringSelect(Base, State, State.Dag.ElemTy)) {
            State.DagGeps.try_emplace(G, std::move(*Off));
            collectSelectDag(Base, State);
            State.Dag.Order.push_back(G);
            return;
          }
        }
      } else {
        SmallMapVector<Value *, APInt, 4> VarOffsets;
        APInt ConstBytes(State.IdxBits, 0);
        if (collectSequentialGepBytes(G, State.DL, State.IdxBits, VarOffsets,
                                      ConstBytes) &&
            ConstBytes.isZero() && VarOffsets.empty() &&
            reachesLoweringSelect(Base, State, /*FixedElemTy=*/nullptr)) {
          State.Resolved[G] = Base;
          collectSelectDag(Base, State);
          State.Dag.Order.push_back(G);
          return;
        }
      }
    }
  }
  if (auto *S = dyn_cast<SelectInst>(V)) {
    if (Value *Trivial = resolveTrivialSelect(S)) {
      State.Resolved[S] = Trivial;
      collectSelectDag(Trivial, State);
      State.Dag.Order.push_back(S);
      return;
    }
    if (S == State.RootSel || needsLowering(S, State.Cache)) {
      State.DagSelects.insert(S);
      collectSelectDag(S->getTrueValue(), State);
      collectSelectDag(S->getFalseValue(), State);
      State.Dag.Order.push_back(S);
      return;
    }
  }
  auto [It, Inserted] = State.LeafToIdx.try_emplace(V, State.Dag.Leaves.size());
  if (Inserted) {
    State.Dag.Leaves.push_back(V);
  }
}

void computeLeafOffsets(DagBuildState &State) {
  State.Dag.LeafHasOffset.assign(State.Dag.Leaves.size(), false);
  if (!State.Dag.ElemTy) {
    return;
  }
  SmallPtrSet<const Value *, 16> RevVisNoGep, RevVisWithGep;
  SmallVector<std::pair<Value *, bool>, 16> RevWL{{State.RootSel, false}};
  while (!RevWL.empty()) {
    auto [Cur, SeenGep] = RevWL.pop_back_val();
    Cur = resolveDagNode(Cur, State.Resolved);
    auto &Vis = SeenGep ? RevVisWithGep : RevVisNoGep;
    if (!Vis.insert(Cur).second) {
      continue;
    }
    if (auto *I = dyn_cast<Instruction>(Cur)) {
      if (State.DagGeps.count(I)) {
        RevWL.push_back(
            {cast<GetElementPtrInst>(I)->getPointerOperand(), true});
        continue;
      }
      if (State.DagSelects.count(I)) {
        auto *S = cast<SelectInst>(I);
        RevWL.push_back({S->getTrueValue(), SeenGep});
        RevWL.push_back({S->getFalseValue(), SeenGep});
        continue;
      }
    }
    if (SeenGep) {
      auto It = State.LeafToIdx.find(Cur);
      assert(It != State.LeafToIdx.end());
      State.Dag.LeafHasOffset[It->second] = true;
    }
  }
}

Value *emitGepOffsetAdd(IRBuilder<InstSimplifyFolder> &Builder, Value *BaseOff,
                        const GepElemOffset &Off, Type *IdxTy) {
  Value *Acc =
      Builder.CreateAdd(BaseOff, ConstantInt::get(IdxTy, Off.ConstElemOff));
  for (const GepOffsetTerm &Term : Off.DynamicTerms) {
    Value *Idx = Builder.CreateSExtOrTrunc(Term.Idx, IdxTy);
    Idx = Builder.CreateMul(Idx, ConstantInt::get(IdxTy, Term.ElemStep));
    Acc = Builder.CreateAdd(Acc, Idx);
  }
  return Acc;
}

// Collapse shared select/GEP DAGs feeding |Sel| into a scalar leaf tag and
// element offset so each consumer dispatches once per distinct leaf pointer
// instead of expanding exponentially.
SelectDag buildSelectDag(SelectInst *Sel, ProvenanceCache &Cache) {
  const DataLayout &DL = Sel->getModule()->getDataLayout();
  DagBuildState State(Sel, Cache, DL);
  State.Dag.ElemTy = chooseDagElemType(State);
  collectSelectDag(Sel, State);
  if (State.DagGeps.empty()) {
    State.Dag.ElemTy = nullptr;
  }
  computeLeafOffsets(State);

  if (State.Dag.ElemTy) {
    bool ForbidDynOff = false;
    for (unsigned i = 0; i < State.Dag.Leaves.size(); ++i) {
      if (State.Dag.LeafHasOffset[i] &&
          leafForbidsDynamicOffset(State.Dag.Leaves[i], State.Dag.ElemTy)) {
        ForbidDynOff = true;
        break;
      }
    }
    if (ForbidDynOff) {
      State.reset(/*AllowGepsFlag=*/false);
      collectSelectDag(Sel, State);
      computeLeafOffsets(State);
    }
  }

  LLVMContext &Ctx = Sel->getContext();
  const bool MultiLeaf = State.Dag.Leaves.size() > 1;
  State.Dag.TagTy = (State.Dag.Leaves.size() == 2) ? Type::getInt1Ty(Ctx)
                                                   : Type::getInt32Ty(Ctx);
  auto makeTagConst = [&](unsigned Idx) -> Value * {
    return (State.Dag.Leaves.size() == 2)
               ? ConstantInt::getBool(Ctx, Idx == 0)
               : ConstantInt::get(State.Dag.TagTy, Idx);
  };

  DenseMap<Value *, Value *> TagMap, OffMap;
  auto getTag = [&](Value *V) -> Value * {
    V = resolveDagNode(V, State.Resolved);
    if (Value *T = TagMap.lookup(V)) {
      return T;
    }
    auto It = State.LeafToIdx.find(V);
    assert(It != State.LeafToIdx.end());
    return makeTagConst(It->second);
  };
  auto getOff = [&](Value *V) -> Value * {
    V = resolveDagNode(V, State.Resolved);
    if (Value *O = OffMap.lookup(V)) {
      return O;
    }
    return ConstantInt::get(State.IdxTy, 0);
  };

  IRBuilder<InstSimplifyFolder> Builder(Sel->getIterator(),
                                        InstSimplifyFolder(DL));
  for (Instruction *I : State.Dag.Order) {
    if (State.Resolved.count(I)) {
      continue;
    }
    if (auto GepIt = State.DagGeps.find(I); GepIt != State.DagGeps.end()) {
      Value *Base = cast<GetElementPtrInst>(I)->getPointerOperand();
      if (MultiLeaf) {
        TagMap[I] = getTag(Base);
      }
      OffMap[I] =
          emitGepOffsetAdd(Builder, getOff(Base), GepIt->second, State.IdxTy);
    } else {
      auto *S = cast<SelectInst>(I);
      if (MultiLeaf) {
        TagMap[S] =
            Builder.CreateSelect(S->getCondition(), getTag(S->getTrueValue()),
                                 getTag(S->getFalseValue()));
      }
      if (State.Dag.ElemTy) {
        OffMap[S] =
            Builder.CreateSelect(S->getCondition(), getOff(S->getTrueValue()),
                                 getOff(S->getFalseValue()));
      }
    }
  }

  State.Dag.FinalOff = State.Dag.ElemTy ? getOff(Sel) : nullptr;
  if (MultiLeaf) {
    State.Dag.FinalTag = getTag(Sel);
  }
  return std::move(State.Dag);
}

void collectForwardSlice(Instruction *Cur, SelectInst *Sel,
                         const SmallPtrSetImpl<const Value *> &FwdSet,
                         SmallPtrSetImpl<Instruction *> &Vis,
                         SmallVectorImpl<Instruction *> &Out) {
  if (Cur == Sel || !FwdSet.count(Cur) || !Vis.insert(Cur).second) {
    return;
  }
  for (Value *Op : Cur->operands()) {
    if (auto *OpI = dyn_cast<Instruction>(Op)) {
      collectForwardSlice(OpI, Sel, FwdSet, Vis, Out);
    }
  }
  Out.push_back(Cur);
}

Value *emitSelectArm(const SelectDag &Dag, SelectInst *Sel,
                     Instruction *Consumer, ArrayRef<Instruction *> Slice,
                     unsigned LeafIdx, Instruction *Term) {
  Value *Base = Dag.Leaves[LeafIdx];
  if (isNullOrUndefPtr(Base)) {
    return Consumer->getType()->isVoidTy()
               ? nullptr
               : UndefValue::get(Consumer->getType());
  }
  Value *ArmBase = Base;
  if (Dag.hasNonZeroOffset(LeafIdx)) {
    ArmBase = GetElementPtrInst::Create(Dag.ElemTy, Base, Dag.FinalOff,
                                        Base->getName() + ".off",
                                        Term->getIterator());
  }
  DenseMap<Value *, Value *> VMap;
  VMap[Sel] = ArmBase;
  for (Instruction *Orig : Slice) {
    Instruction *Clone = Orig->clone();
    for (Use &U : Clone->operands()) {
      if (Value *M = VMap.lookup(U.get())) {
        U.set(M);
      }
    }
    Clone->insertBefore(Term->getIterator());
    VMap[Orig] = Clone;
  }
  Instruction *CloneC = Consumer->clone();
  for (Use &U : CloneC->operands()) {
    if (Value *M = VMap.lookup(U.get())) {
      U.set(M);
    }
  }
  CloneC->insertBefore(Term->getIterator());
  return CloneC;
}

Value *emitSelectDispatch(const SelectDag &Dag, SelectInst *Sel,
                          Instruction *Consumer, ArrayRef<Instruction *> Slice,
                          unsigned Idx, Instruction *InsertPt) {
  if (Idx + 1 == Dag.Leaves.size()) {
    return emitSelectArm(Dag, Sel, Consumer, Slice, Idx, InsertPt);
  }
  Value *BranchCond = Dag.FinalTag;
  if (Dag.Leaves.size() > 2) {
    BranchCond = new ICmpInst(InsertPt->getIterator(), ICmpInst::ICMP_EQ,
                              Dag.FinalTag, ConstantInt::get(Dag.TagTy, Idx));
  }
  Instruction *ThenTerm = nullptr, *ElseTerm = nullptr;
  SplitBlockAndInsertIfThenElse(BranchCond, InsertPt, &ThenTerm, &ElseTerm);
  Value *ThenVal = emitSelectArm(Dag, Sel, Consumer, Slice, Idx, ThenTerm);
  Value *ElseVal =
      emitSelectDispatch(Dag, Sel, Consumer, Slice, Idx + 1, ElseTerm);
  if (Consumer->getType()->isVoidTy()) {
    return nullptr;
  }
  PHINode *Merge =
      PHINode::Create(Consumer->getType(), 2, "", InsertPt->getIterator());
  Merge->addIncoming(ThenVal, ThenTerm->getParent());
  Merge->addIncoming(ElseVal, ElseTerm->getParent());
  return Merge;
}

bool eliminateSelect(SelectInst *Sel, ProvenanceCache &Cache) {
  if (Value *Trivial = resolveTrivialSelect(Sel)) {
    Sel->replaceAllUsesWith(Trivial);
    Sel->eraseFromParent();
    return true;
  }

  SmallPtrSet<const Value *, 32> FwdSet{Sel};
  SmallVector<Instruction *, 16> FwdOrder, Consumers, Worklist{Sel};
  SmallPtrSet<Instruction *, 16> ConsumerSet;
  while (!Worklist.empty()) {
    Instruction *Cur = Worklist.pop_back_val();
    for (User *U : Cur->users()) {
      auto *UI = dyn_cast<Instruction>(U);
      if (!UI) {
        return false;
      }
      if (isa<GetElementPtrInst>(UI)) {
        if (FwdSet.insert(UI).second) {
          FwdOrder.push_back(UI);
          Worklist.push_back(UI);
        }
      } else if (ConsumerSet.insert(UI).second) {
        Consumers.push_back(UI);
      }
    }
  }

  for (Instruction *C : Consumers) {
    if (!isSupportedConsumer(C, FwdSet)) {
      return false;
    }
  }
  if (Consumers.empty()) {
    SmallVector<WeakTrackingVH, 16> Dead;
    for (Instruction *I : llvm::reverse(FwdOrder)) {
      Dead.push_back(I);
    }
    Dead.push_back(Sel);
    RecursivelyDeleteTriviallyDeadInstructionsPermissive(Dead);
    return true;
  }

  SelectDag Dag = buildSelectDag(Sel, Cache);
  if (Dag.Leaves.size() == 1) {
    Value *Rep = Dag.Leaves[0];
    if (Dag.hasNonZeroOffset(0)) {
      Rep = GetElementPtrInst::Create(Dag.ElemTy, Rep, Dag.FinalOff,
                                      Rep->getName() + ".off",
                                      Sel->getIterator());
    }
    Sel->replaceAllUsesWith(Rep);
    SmallVector<WeakTrackingVH, 16> Dead;
    for (Instruction *I : Dag.Order) {
      Dead.push_back(I);
    }
    RecursivelyDeleteTriviallyDeadInstructionsPermissive(Dead);
    return true;
  }

  for (Instruction *C : Consumers) {
    SmallVector<Instruction *, 8> Slice;
    SmallPtrSet<Instruction *, 16> Visited;
    for (Value *Op : C->operands()) {
      if (auto *OpI = dyn_cast<Instruction>(Op)) {
        collectForwardSlice(OpI, Sel, FwdSet, Visited, Slice);
      }
    }
    Value *FinalVal = emitSelectDispatch(Dag, Sel, C, Slice, 0, C);
    if (FinalVal) {
      C->replaceAllUsesWith(FinalVal);
    }
    C->eraseFromParent();
  }

  SmallVector<WeakTrackingVH, 16> Dead;
  for (Instruction *I : FwdOrder) {
    Dead.push_back(I);
  }
  for (Instruction *I : Dag.Order) {
    Dead.push_back(I);
  }
  RecursivelyDeleteTriviallyDeadInstructionsPermissive(Dead);
  return true;
}

bool runOnFunction(Function &F) {
  if (F.isDeclaration()) {
    return false;
  }
  ProvenanceCache Cache;
  bool HasPhi = false;
  bool HasSelect = false;
  for (BasicBlock &BB : F) {
    for (Instruction &I : BB) {
      if (needsLowering(&I, Cache)) {
        HasPhi |= isa<PHINode>(&I);
        HasSelect |= isa<SelectInst>(&I);
      }
    }
  }
  if (!HasPhi && !HasSelect) {
    return false;
  }

  bool Changed = BitcastUtils::RemoveCstExprFromFunction(&F);
  if (Changed) {
    Cache.clear();
  }
  if (HasPhi) {
    DominatorTree DT(F);
    ReversePostOrderTraversal<Function *> RPOT(&F);
    bool PhiChanged = true;
    while (PhiChanged) {
      PhiChanged = false;
      for (BasicBlock *BB : RPOT) {
        for (PHINode &Phi : llvm::make_early_inc_range(BB->phis())) {
          if (needsLowering(&Phi, Cache) ||
              (isConstantPtr(&Phi) &&
               feedsIncompatibleSelectOrPhi(&Phi, Cache, /*PhiOnly=*/true))) {
            if (convertAcyclicPhi(&Phi, DT)) {
              PhiChanged = true;
              Changed = true;
              Cache.clear();
            }
          }
        }
      }
    }
  }

  // Collect selects in RPO and eliminate in reverse so downstream selects are
  // resolved before their inputs.
  SmallVector<WeakTrackingVH, 16> Selects;
  ReversePostOrderTraversal<Function *> RPOT(&F);
  for (BasicBlock *BB : RPOT) {
    for (Instruction &I : *BB) {
      if (auto *Sel = dyn_cast<SelectInst>(&I)) {
        if (needsLowering(Sel, Cache)) {
          Selects.push_back(Sel);
        }
      }
    }
  }
  for (auto It = Selects.rbegin(); It != Selects.rend(); ++It) {
    if (!It->pointsToAliveValue()) {
      continue;
    }
    if (auto *Sel = dyn_cast<SelectInst>(static_cast<Value *>(*It))) {
      if (eliminateSelect(Sel, Cache)) {
        Changed = true;
        Cache.clear();
      }
    }
  }

  return Changed;
}

} // namespace

PreservedAnalyses
clspv::LowerConstantPointerSelectsPass::run(Module &M,
                                            ModuleAnalysisManager &) {
  if (clspv::Option::ModuleConstantsInStorageBuffer() &&
      !clspv::Option::ConstantArgsInUniformBuffer()) {
    return PreservedAnalyses::all();
  }

  bool Changed = inlineRequiredCalls(M);
  for (Function &F : M) {
    Changed |= runOnFunction(F);
  }

  return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
}
