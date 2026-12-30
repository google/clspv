// Copyright 2019 The Clspv Authors. All rights reserved.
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

#include <vector>

#include "llvm/ADT/DenseSet.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Module.h"
#include "llvm/Support/raw_ostream.h"

#include "BitcastUtils.h"
#include "Constants.h"
#include "clspv/AddressSpace.h"
#include "clspv/Option.h"

#include "NormalizeGlobalVariable.h"

#define DEBUG_TYPE "NormalizeGlobalVariable"

using namespace llvm;

namespace {

// Returns the sole non-array, non-struct type contained in |type|. If |stop_ty|
// is provided, stops recursion at |stop_ty| and treats it as a leaf type.
// Returns nullptr if there is no unique contained type.
Type *SoleContainedType(Type *type, Type *stop_ty = nullptr) {
  if (type == stop_ty) {
    return type;
  }
  if (auto *array_ty = dyn_cast<ArrayType>(type)) {
    return SoleContainedType(array_ty->getArrayElementType(), stop_ty);
  } else if (auto *struct_ty = dyn_cast<StructType>(type)) {
    Type *unique_ty = nullptr;
    for (auto ele_ty : struct_ty->elements()) {
      if (unique_ty == nullptr) {
        unique_ty = SoleContainedType(ele_ty, stop_ty);
        if (!unique_ty)
          return nullptr;
      } else if (unique_ty != SoleContainedType(ele_ty, stop_ty)) {
        return nullptr;
      }
    }
    return unique_ty;
  }

  return type;
}

// Returns the number of subtypes in |type|.
uint64_t GetNumElements(Type *type) {
  if (type->isStructTy()) {
    return type->getStructNumElements();
  } else if (type->isArrayTy()) {
    return type->getArrayNumElements();
  } else {
    return 0;
  }
}

// Flattens |constant| into |flattened|. |flattened| is populated with all
// arrays and structs broken down into constituent constants, stopping at
// constants of type |stop_ty| if provided.
void FlattenConstant(Constant *constant, std::vector<Constant *> *flattened,
                     Type *stop_ty = nullptr) {
  if (constant->getType() == stop_ty) {
    flattened->push_back(constant);
    return;
  }
  uint64_t num_elements = GetNumElements(constant->getType());
  for (uint64_t i = 0; i != num_elements; ++i) {
    auto *const_element = constant->getAggregateElement(i);
    auto *element_ty = const_element->getType();
    if (element_ty == stop_ty) {
      flattened->push_back(const_element);
    } else if (element_ty->isArrayTy() || element_ty->isStructTy()) {
      FlattenConstant(const_element, flattened, stop_ty);
    } else if (auto caz = dyn_cast<ConstantAggregateZero>(const_element)) {
      for (size_t i = 0; i != GetNumElements(element_ty); ++i) {
        if (element_ty->isStructTy()) {
          flattened->push_back(caz->getStructElement(i));
        } else {
          flattened->push_back(caz->getSequentialElement());
        }
      }
    } else if (auto cds = dyn_cast<ConstantDataSequential>(const_element)) {
      for (uint64_t i = 0; i != GetNumElements(element_ty); ++i) {
        auto *element = cds->getElementAsConstant(i);
        flattened->push_back(element);
      }
    } else {
      flattened->push_back(const_element);
    }
  }
}

// Returns a constant for |new_type| out |elements|. |ele_index| is used to
// index correctly into the full array of elements.
Constant *BuildConstant(Type *new_type, const std::vector<Constant *> elements,
                        uint64_t *ele_index, Type *stop_ty = nullptr) {
  auto GetSubType = [](Type *type, uint64_t element) {
    if (type->isStructTy()) {
      return type->getContainedType(element);
    } else if (type->isArrayTy()) {
      return type->getArrayElementType();
    }
    return type;
  };

  std::vector<Constant *> constants;
  uint64_t num_eles = GetNumElements(new_type);
  for (uint64_t i = 0; i != num_eles; ++i) {
    auto *subtype = GetSubType(new_type, i);
    if (subtype != stop_ty && (subtype->isArrayTy() || subtype->isStructTy())) {
      constants.push_back(BuildConstant(subtype, elements, ele_index, stop_ty));
    } else {
      constants.push_back(elements[*ele_index]);
      ++(*ele_index);
    }
  }

  // Generate the new constant.
  if (auto struct_ty = dyn_cast<StructType>(new_type)) {
    return ConstantStruct::get(struct_ty, constants);
  } else {
    return ConstantArray::get(cast<ArrayType>(new_type), constants);
  }
}

// Returns |init| represented as |new_type|.
Constant *TranslateConstant(Constant *init, Type *new_type,
                            Type *stop_ty = nullptr) {
  assert(init->getType()->isStructTy() || init->getType()->isArrayTy());

  std::vector<Constant *> flattened;
  FlattenConstant(init, &flattened, stop_ty);
  uint64_t ele_index = 0;
  auto *new_constant = BuildConstant(new_type, flattened, &ele_index, stop_ty);
  return new_constant;
}

// Returns true if |GV| can be normalized to |to_type|. |gv_contained_ty| is
// the sole contained type in |GV|.
bool VariableNeedsNormalized(GlobalVariable *GV, Type *gv_contained_ty,
                             Type *to_type, Type *stop_ty = nullptr) {
  auto gv_pointee = GV->getValueType();
  if (gv_pointee == to_type)
    return false;

  if (!gv_pointee->isStructTy() && !gv_pointee->isArrayTy())
    return false;

  if (!to_type->isStructTy() && !to_type->isArrayTy())
    return false;

  const auto &DL = GV->getParent()->getDataLayout();
  if (DL.getTypeStoreSize(gv_pointee) != DL.getTypeStoreSize(to_type))
    return false;

  auto *ce_contained_ty = SoleContainedType(to_type, stop_ty);
  if (gv_contained_ty == ce_contained_ty)
    return true;

  return false;
}

// Normalize the user |user| of |GV|. Generates a global variable with
// appropriate initializer and replaces uses of |user| with the new variable.
GlobalVariable *NormalizeVariable(GlobalVariable *GV, User *user, Type *to_type,
                                  Type *stop_ty = nullptr) {
  Constant *new_initializer = nullptr;
  if (GV->hasInitializer()) {
    auto *initializer = GV->getInitializer();
    new_initializer = TranslateConstant(initializer, to_type, stop_ty);
  }

  GlobalVariable *new_gv = new GlobalVariable(
      *GV->getParent(), to_type, GV->isConstant(), GV->getLinkage(),
      new_initializer, "", nullptr, GV->getThreadLocalMode(),
      GV->getType()->getPointerAddressSpace(), GV->isExternallyInitialized());
  new_gv->takeName(GV);
  user->replaceUsesOfWith(GV, new_gv);

  return new_gv;
}

// Normalize the users of |GV|.
void NormalizeVariableUsers(GlobalVariable *GV) {
  SmallVector<User *, 8> users(GV->users());
  DenseMap<Type *, GlobalVariable *> reuse;
  for (auto *user : users) {
    // ConstantExpr users cannot be updated with replaceUsesOfWith. They are
    // expanded into instructions by SimplifyPointerBitcastPass.
    auto *gep = dyn_cast<GetElementPtrInst>(user);
    if (!gep)
      continue;

    Type *to_type = gep->getSourceElementType();
    Type *stop_ty = nullptr;
    Type *gv_contained_ty = SoleContainedType(GV->getValueType());
    bool rewrite_byte_gep = false;
    if (gv_contained_ty && GV->getValueType()->isStructTy() &&
        gep->getNumIndices() == 1 &&
        (to_type->isIntegerTy(8) || BitcastUtils::IsByteArrayTy(to_type))) {
      const auto &DL = GV->getParent()->getDataLayout();
      uint64_t elem = DL.getTypeAllocSize(gv_contained_ty);
      uint64_t total = DL.getTypeStoreSize(GV->getValueType());
      uint64_t stride = DL.getTypeAllocSize(to_type);
      if (elem && stride && total && (stride % elem) == 0 &&
          (total % stride) == 0) {
        Type *inner = stride == elem
                          ? gv_contained_ty
                          : ArrayType::get(gv_contained_ty, stride / elem);
        to_type = ArrayType::get(inner, total / stride);
        rewrite_byte_gep = true;
      }
    }
    if (!gv_contained_ty && to_type) {
      Type *target_ele_ty = to_type;
      while (auto *arr_ty = dyn_cast<ArrayType>(target_ele_ty)) {
        target_ele_ty = arr_ty->getArrayElementType();
      }
      if (target_ele_ty != to_type) {
        stop_ty = target_ele_ty;
        gv_contained_ty = SoleContainedType(GV->getValueType(), stop_ty);
      }
    }
    if (!gv_contained_ty)
      continue;

    if (!VariableNeedsNormalized(GV, gv_contained_ty, to_type, stop_ty))
      continue;

    if (reuse.count(to_type)) {
      user->replaceUsesOfWith(GV, reuse[to_type]);
    } else if (to_type) {
      reuse[to_type] = NormalizeVariable(GV, user, to_type, stop_ty);
    }
    if (rewrite_byte_gep) {
      BitcastUtils::RewriteSingleIndexGEPIntoArray(gep, to_type);
    }
  }

  GV->removeDeadConstantUsers();
  if (GV->use_empty() &&
      GV->getName() != clspv::ClusteredConstantsVariableName()) {
    GV->eraseFromParent();
  }
}

} // namespace

namespace clspv {

bool IsRehomedPrivatePointer(const llvm::Value *Ptr,
                             const llvm::CallBase *CallContext,
                             llvm::DenseMap<const llvm::Value *, bool> *Cache) {
  if (!Ptr || !Ptr->getType()->isPointerTy()) {
    return false;
  }
  unsigned AS = Ptr->getType()->getPointerAddressSpace();
  if (AS != AddressSpace::Global && AS != AddressSpace::Constant) {
    return false;
  }
  if (!CallContext && Cache) {
    auto It = Cache->find(Ptr);
    if (It != Cache->end()) {
      return It->second;
    }
  }

  constexpr int kNoContext = -1;
  // Cap tracked call contexts so deep or wide call graphs stay bounded;
  // exceeding the cap (or hitting a recursive call cycle) conservatively falls
  // back to context-insensitive tracing.
  constexpr size_t kMaxCallContexts = 64;
  struct ContextNode {
    const CallBase *Call;
    int Parent;
  };
  SmallVector<ContextNode, 8> Contexts;
  int InitCtx = kNoContext;
  if (CallContext) {
    Contexts.push_back({CallContext, kNoContext});
    InitCtx = 0;
  }
  auto pushContext = [&](const CallBase *CB, int Parent) -> int {
    for (int C = Parent; C >= 0; C = Contexts[C].Parent) {
      if (Contexts[C].Call == CB) {
        return kNoContext;
      }
    }
    if (Contexts.size() >= kMaxCallContexts) {
      return kNoContext;
    }
    int Id = static_cast<int>(Contexts.size());
    Contexts.push_back({CB, Parent});
    return Id;
  };

  SmallDenseSet<std::pair<const Value *, int>, 16> Visited;
  SmallVector<std::pair<const Value *, int>, 8> Worklist;
  Worklist.push_back({Ptr, InitCtx});

  bool Found = false;
  while (!Worklist.empty()) {
    auto [Cur, Ctx] = Worklist.pop_back_val();
    if (!Cur || !Cur->getType()->isPointerTy()) {
      continue;
    }
    if (Ctx == kNoContext && Cache) {
      auto It = Cache->find(Cur);
      if (It != Cache->end()) {
        if (It->second) {
          Found = true;
          break;
        }
        continue;
      }
    }
    if (!Visited.insert({Cur, Ctx}).second) {
      continue;
    }
    if (const auto *GV = dyn_cast<GlobalVariable>(Cur)) {
      if ((GV->getType()->getAddressSpace() == AddressSpace::Constant &&
           !Option::ModuleConstantsInStorageBuffer()) ||
          IsCompilerGeneratedConstVar(*GV)) {
        Found = true;
        break;
      }
      continue;
    }
    if (const auto *Arg = dyn_cast<Argument>(Cur)) {
      const Function *F = Arg->getParent();
      if (F->getCallingConv() != CallingConv::SPIR_KERNEL) {
        if (Ctx >= 0 && Contexts[Ctx].Call->getCalledFunction() == F) {
          if (Arg->getArgNo() < Contexts[Ctx].Call->arg_size()) {
            Worklist.push_back(
                {Contexts[Ctx].Call->getArgOperand(Arg->getArgNo()),
                 Contexts[Ctx].Parent});
          }
        } else {
          for (const User *U : F->users()) {
            if (const auto *Call = dyn_cast<CallBase>(U)) {
              if (Call->getCalledFunction() == F &&
                  Arg->getArgNo() < Call->arg_size()) {
                Worklist.push_back(
                    {Call->getArgOperand(Arg->getArgNo()), kNoContext});
              }
            }
          }
        }
      }
      continue;
    }
    if (const auto *CB = dyn_cast<CallBase>(Cur)) {
      const Function *Callee = CB->getCalledFunction();
      if (Callee && !Callee->isDeclaration() &&
          Callee->getReturnType()->isPointerTy()) {
        int NextCtx = pushContext(CB, Ctx);
        for (const BasicBlock &CBB : *Callee) {
          if (const auto *RI = dyn_cast<ReturnInst>(CBB.getTerminator())) {
            Worklist.push_back({RI->getReturnValue(), NextCtx});
          }
        }
        continue;
      }
    }
    if (const auto *SI = dyn_cast<SelectInst>(Cur)) {
      Worklist.push_back({SI->getTrueValue(), Ctx});
      Worklist.push_back({SI->getFalseValue(), Ctx});
      continue;
    }
    if (const auto *PN = dyn_cast<PHINode>(Cur)) {
      for (const Value *Inc : PN->incoming_values()) {
        Worklist.push_back({Inc, Ctx});
      }
      continue;
    }
    const Value *Stripped = getUnderlyingObject(Cur, /*MaxLookup=*/1);
    if (Stripped != Cur) {
      Worklist.push_back({Stripped, Ctx});
    }
  }
  if (!CallContext && Cache) {
    (*Cache)[Ptr] = Found;
  }
  return Found;
}

void NormalizeGlobalVariables(Module &M) {
  SmallVector<GlobalVariable *, 8> globals;
  for (auto &GV : M.globals()) {
    if (GV.hasInitializer() && GV.getType()->getPointerAddressSpace() ==
                                   clspv::AddressSpace::Constant) {
      globals.push_back(&GV);
    }
  }

  for (auto *GV : globals) {
    NormalizeVariableUsers(GV);
  }
}

PreservedAnalyses NormalizeGlobalVariablesPass::run(Module &M,
                                                    ModuleAnalysisManager &) {
  PreservedAnalyses PA;
  NormalizeGlobalVariables(M);
  return PA;
}
} // namespace clspv
