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

#ifndef _CLSPV_LIB_SUBGROUP_UNIFORMITY_ANALYSIS_H
#define _CLSPV_LIB_SUBGROUP_UNIFORMITY_ANALYSIS_H

#include <cstdint>

#include "llvm/IR/PassManager.h"
#include "llvm/Support/raw_ostream.h"

#include "BuiltinsEnum.h"

namespace llvm {
class BasicBlock;
class CallInst;
class DominatorTree;
class Function;
class Instruction;
class PHINode;
class PostDominatorTree;
class Value;
} // namespace llvm

namespace clspv {

// Conservative per-function subgroup-uniformity analysis result.
//
// Queries prove when an IR value, branch/switch terminator, PHI control-flow
// merge, or CFG reachability relation is uniform across all active invocations
// in a subgroup. Queries are evaluated on demand against the current IR and
// dominator/post-dominator trees, so CFG-preserving passes (such as
// LowerIntelSubgroupMatrixPass) can query newly created instructions without
// rebuilding the analysis.
//
// Conservative limitations:
// - Value queries visit at most 128 unmemoized IR values; exhausting this
//   budget conservatively returns false (non-uniform).
// - Control-flow region walks visit at most 32 basic blocks; larger regions
//   conservatively return false.
// - Invocation-ID uniformity (get_local_id/get_global_id and
//   __spirv_{Local,Global}InvocationId) requires a SPIR_KERNEL with
//   reqd_work_group_size metadata and uniform workgroup sizes. Any dimension of
//   size 1 is always uniform; under packed32-row-ac-col-b with
//   reqd_work_group_size.x divisible by 16 and no image/sampler usage,
//   dimensions Y and Z are also uniform (linear X-major subgroup walk order).
// - Non-kernel function arguments, private/generic loads, volatile/atomic
//   loads, and calls outside the allowlisted pure/uniform builtins or
//   non-convergent readnone LLVM intrinsics conservatively return false.
class SubgroupUniformityInfo {
public:
  // Tracks which invocation-ID dimensions (X=0, Y=1, Z=2) are guaranteed
  // subgroup-uniform throughout the analyzed function.
  struct UniformInvocationIdDims {
    bool Dim[3] = {false, false, false};

    // Returns true if invocation-ID dimension D (0=X, 1=Y, 2=Z) is uniform.
    bool isDimUniform(uint64_t D) const { return D < 3 && Dim[D]; }

    // Returns true if any invocation-ID dimension is uniform.
    bool any() const { return Dim[0] || Dim[1] || Dim[2]; }
  };

  SubgroupUniformityInfo() = default;
  SubgroupUniformityInfo(const llvm::Function &F, const llvm::DominatorTree &DT,
                         const llvm::PostDominatorTree &PDT,
                         bool UsePacked32Layout);

  // Invalidates this result if it is not preserved or if either the dominator
  // or post-dominator tree was invalidated.
  bool invalidate(llvm::Function &F, const llvm::PreservedAnalyses &PA,
                  llvm::FunctionAnalysisManager::Invalidator &Inv);

  // Returns true if invocation-ID dimension Dim (0=X, 1=Y, 2=Z) is guaranteed
  // subgroup-uniform in the analyzed function.
  bool isInvocationIdDimUniform(uint64_t Dim) const {
    return UniformDims.isDimUniform(Dim);
  }

  // Conservatively returns true if V is guaranteed to have the same value
  // across all active lanes in a subgroup.
  bool isUniform(const llvm::Value *V) const;

  // Conservatively returns true if Term is an unconditional branch or a
  // conditional branch/switch whose condition is subgroup-uniform.
  bool isTerminatorUniform(const llvm::Instruction *Term) const;

  // Conservatively returns true if control flow selecting among PN's incoming
  // edges is subgroup-uniform from PN's immediate dominator to each reachable
  // incoming block.
  bool isPhiControlFlowUniform(const llvm::PHINode *PN) const;

  // Conservatively returns true if every non-reconverged branch/switch along
  // paths from FromBB (which must dominate ToBB) to ToBB is subgroup-uniform.
  // Also conservatively checks FromBB's and ToBB's terminators (for example,
  // rejecting a ToBB with a divergent self-loop backedge).
  bool isControlFlowUniform(const llvm::BasicBlock *FromBB,
                            const llvm::BasicBlock *ToBB) const;

  // Prints a human-readable summary of uniform invocation-ID dimensions,
  // arguments, basic block control flow, instructions, PHI control flow, and
  // terminators for testing and debugging.
  void print(llvm::raw_ostream &OS) const;

  // Returns true if BT is a workgroup/subgroup query builtin whose return value
  // is inherently subgroup-uniform (independent of lane ID).
  static bool isUniformSubgroupBuiltin(Builtins::BuiltinType BT);

  // Returns true if CI invokes a pure OpenCL value builtin in an arithmetic,
  // conversion, geometric, math, or relational category with no pointer
  // arguments (safe to treat as lane-independent and non-writing).
  static bool isPureValueOpenCLBuiltin(Builtins::BuiltinType BT,
                                       const llvm::CallInst *CI);

private:
  const llvm::Function *F = nullptr;
  const llvm::DominatorTree *DT = nullptr;
  const llvm::PostDominatorTree *PDT = nullptr;
  UniformInvocationIdDims UniformDims;
};

// New Pass Manager analysis computing SubgroupUniformityInfo for a function.
class SubgroupUniformityAnalysis
    : public llvm::AnalysisInfoMixin<SubgroupUniformityAnalysis> {
  friend llvm::AnalysisInfoMixin<SubgroupUniformityAnalysis>;
  static llvm::AnalysisKey Key;

public:
  using Result = SubgroupUniformityInfo;

  // Computes SubgroupUniformityInfo for F using DominatorTreeAnalysis,
  // PostDominatorTreeAnalysis, and the active clspv options.
  SubgroupUniformityInfo run(llvm::Function &F,
                             llvm::FunctionAnalysisManager &FAM);
};

// Printer pass for SubgroupUniformityAnalysis, intended for lit-based testing.
class SubgroupUniformityPrinterPass
    : public llvm::RequiredPassInfoMixin<SubgroupUniformityPrinterPass> {
public:
  explicit SubgroupUniformityPrinterPass(llvm::raw_ostream &OS = llvm::errs())
      : OS(OS) {}

  // Prints SubgroupUniformityInfo for F to OS and preserves all analyses.
  llvm::PreservedAnalyses run(llvm::Function &F,
                              llvm::FunctionAnalysisManager &FAM);

private:
  llvm::raw_ostream &OS;
};

} // namespace clspv

#endif // _CLSPV_LIB_SUBGROUP_UNIFORMITY_ANALYSIS_H
