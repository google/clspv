// Copyright 2022 The Clspv Authors. All rights reserved.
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

#ifndef _CLSPV_LIB_BITCAST_UTILS_PASS_H
#define _CLSPV_LIB_BITCAST_UTILS_PASS_H

#include "llvm/IR/DataLayout.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Instructions.h"

#include "clspv/AddressSpace.h"

using namespace llvm;

namespace BitcastUtils {

Type *reworkUnsizedType(const DataLayout &DL, Type *Ty,
                        unsigned *steps = nullptr);

size_t SizeInBits(const DataLayout &DL, Type *Ty);
size_t SizeInBits(IRBuilder<> &builder, Type *Ty);

Type *GetEleType(Type *Ty);
unsigned GetNumEle(Type *Ty);

void ExtractFromArray(IRBuilder<> &Builder, SmallVector<Value *, 8> &Values,
                      bool isPackedStructSource = false,
                      unsigned DstTySize = 0);
void ExtractFromVector(IRBuilder<> &Builder, SmallVector<Value *, 8> &Values);
void BitcastIntoVector(IRBuilder<> &Builder, SmallVector<Value *, 8> &Values,
                       unsigned NumElePerVec, Type *Ty);
void ConvertInto(Type *Ty, IRBuilder<> &Builder,
                 SmallVector<Value *, 8> &Values);

bool RemoveCstExprFromFunction(Function *F);

bool IsImplicitCasts(Module &M, DenseMap<Value *, Type *> &type_cache,
                     Instruction &I, Value *&source, Type *&source_ty,
                     Type *&dest_ty, bool ReplacePhysicalPointerBitcasts,
                     bool reworkUnsizedTy = true);

unsigned PointerOperandNum(Instruction *inst, Value *source = nullptr);

// Returns the type of the data operated on by `call` if it is an atomic
// builtin call or an `OpAtomicXXX` SPIR-V op intrinsic call, or nullptr if
// `call` is not recognized as an atomic operation.
Type *GetAtomicCallDataTy(CallInst *call);

SmallVector<size_t, 4> getEleTypesBitWidths(Type *Ty, const DataLayout &DL,
                                            Type *BaseTy = nullptr);

Type *GetIndexTy(IRBuilder<> &Builder);
ConstantInt *GetIndexTyConst(IRBuilder<> &Builder, uint64_t C);

Value *CreateDiv(IRBuilder<> &Builder, unsigned div, Value *Val);
Value *CreateMul(IRBuilder<> &Builder, unsigned mul, Value *Val);
Value *CreateRem(IRBuilder<> &Builder, unsigned rem, Value *Val);
Value *CreateAdd(IRBuilder<> &Builder, Value *LHS, Value *RHS);

bool IsArrayLike(StructType *Ty);
bool IsComplexStruct(const DataLayout &DL, Type *Ty);

bool FindAliasingContainedType(Type *ContainingTy, Type *TargetTy, int &Steps,
                               bool &PerfectMatch, const DataLayout &DL,
                               bool StrictStruct = false);

void ExtractOffsetFromStruct(const DataLayout &DataLayout, ConstantInt *Cst,
                             StructType *STy, int64_t &CstVal,
                             size_t &SmallerBitWidths);
void ExtractOffsetFromGEP(const DataLayout &DataLayout, IRBuilder<> &Builder,
                          GetElementPtrInst *GEP, int64_t &CstVal,
                          Value *&DynVal, size_t &SmallerBitWidths);

int64_t GoThroughTypeAtOffset(const DataLayout &DataLayout,
                              IRBuilder<> &Builder, Type *InitialTy, Type *Ty,
                              Type *TargetTy, int64_t Offset,
                              SmallVector<Value *, 2> *Idxs);

bool IsClspvResourceOrLocal(Value *val);

// Returns whether GetIdxsForTyFromOffset can convert the dynamic offset
// 'CstVal + DynVal', in units of 'SmallerBitWidths' bits, into the indices to
// access 'DstTy' in 'SrcTy' without dropping a remainder.
bool IsDynOffsetExactForTy(const DataLayout &DataLayout, Type *SrcTy,
                           Type *DstTy, int64_t CstVal, Value *DynVal,
                           size_t SmallerBitWidths);

SmallVector<Value *, 2>
GetIdxsForTyFromOffset(const DataLayout &DataLayout, IRBuilder<> &Builder,
                       Type *SrcTy, Type *DstTy, int64_t CstVal, Value *DynVal,
                       size_t SmallerBitWidths, Value *Src);

bool IsGVConstantGEP(GetElementPtrInst *GEP);

// Returns true if |Ty| is a non-empty array of i8 (i.e. [N x i8] with N > 0).
bool IsByteArrayTy(Type *Ty);

// Rewrites a single-index GEP |GEP| into a two-index GEP into |ArrTy| with a
// leading zero index, preserving the inbounds flag, replacing all uses, and
// erasing |GEP|.
void RewriteSingleIndexGEPIntoArray(GetElementPtrInst *GEP, Type *ArrTy);
} // namespace BitcastUtils

#endif // _CLSPV_LIB_BITCAST_UTILS_PASS_H
