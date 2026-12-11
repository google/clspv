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

#ifndef _CLSPV_LIB_CROSS_LANE_LOAD_RACE_FREEDOM_ANALYSIS_H
#define _CLSPV_LIB_CROSS_LANE_LOAD_RACE_FREEDOM_ANALYSIS_H

#include "llvm/IR/PassManager.h"
#include "llvm/Support/raw_ostream.h"

namespace llvm {
class Function;
class LoadInst;
} // namespace llvm

namespace clspv {

// Conservative per-function memory race-freedom analysis for cross-lane loads.
//
// Determines whether a load from __constant, __global, or __local memory has no
// unsynchronized conflicting writes before it (RAW) or after it (WAR) in the
// CFG, making it safe for another lane in the subgroup to issue the load
// directly (for example, when folding Matrix A loads to avoid subgroup
// shuffles). Queries inspect the IR on demand and carry no cached IR state.
//
// Conservative limitations:
// - Scope is intra-procedural and restricted to SPIR_KERNEL functions (except
//   for loads from __constant memory or constant global variables); non-kernel
//   functions conservatively return false because caller writes are invisible.
// - Only simple (non-volatile, non-atomic) loads from __constant, __global,
//   and __local address spaces are proven race-free; volatile, atomic,
//   private, generic, and other loads conservatively return false.
// - Backward (RAW) and forward (WAR) CFG traversals visit at most 64 basic
//   blocks; larger unsynchronized regions conservatively return false.
// - Barrier flag and SPIR-V OpControlBarrier operand evaluation is limited to
//   constant integer expressions up to recursion depth 12 over a small set of
//   arithmetic/bitwise/select/eq/ne ops; deeper or dynamic expressions are
//   conservatively not recognized as fencing barriers.
// - Base-object peeling follows at most 32 GEP/bitcast/addrspacecast steps.
// - Backward RAW checks treat any write to the same (or generic) address space
//   as potentially aliasing. Forward WAR checks in portable layout only treat
//   distinct __global kernel arguments as non-aliasing when at least one has
//   the noalias attribute; under packed32-row-ac-col-b, distinct __global
//   kernel arguments are assumed non-aliasing for WAR checks so non-restrict
//   GEMM kernels retain shuffle-free direct folding.
// - Atomic RMW/cmpxchg instructions on the same or generic address space, and
//   calls that may write memory outside an explicit read-only/pure allowlist
//   (or onlyAccessesInaccessibleMemory()), are conservatively treated as
//   writes.
class CrossLaneLoadRaceFreedomInfo {
public:
  CrossLaneLoadRaceFreedomInfo() = default;
  CrossLaneLoadRaceFreedomInfo(const llvm::Function &F, bool UsePacked32Layout)
      : F(&F), UsePacked32Layout(UsePacked32Layout) {}

  // Conservatively returns true if LI has no unsynchronized RAW or WAR memory
  // races across subgroup lanes.
  bool isRaceFree(const llvm::LoadInst *LI) const;

  // Prints the race-freedom classification ([RACE_FREE] or [MAY_RACE]) for
  // every LoadInst in the analyzed function for testing and debugging.
  void print(llvm::raw_ostream &OS) const;

private:
  const llvm::Function *F = nullptr;
  bool UsePacked32Layout = false;
};

// New Pass Manager analysis producing CrossLaneLoadRaceFreedomInfo for a
// function.
class CrossLaneLoadRaceFreedomAnalysis
    : public llvm::AnalysisInfoMixin<CrossLaneLoadRaceFreedomAnalysis> {
  friend llvm::AnalysisInfoMixin<CrossLaneLoadRaceFreedomAnalysis>;
  static llvm::AnalysisKey Key;

public:
  using Result = CrossLaneLoadRaceFreedomInfo;

  // Constructs CrossLaneLoadRaceFreedomInfo for F using the active clspv layout
  // option.
  CrossLaneLoadRaceFreedomInfo run(llvm::Function &F,
                                   llvm::FunctionAnalysisManager &FAM);
};

// Printer pass for CrossLaneLoadRaceFreedomAnalysis, intended for lit-based
// testing.
class CrossLaneLoadRaceFreedomPrinterPass
    : public llvm::RequiredPassInfoMixin<CrossLaneLoadRaceFreedomPrinterPass> {
public:
  explicit CrossLaneLoadRaceFreedomPrinterPass(
      llvm::raw_ostream &OS = llvm::errs())
      : OS(OS) {}

  // Prints CrossLaneLoadRaceFreedomInfo for F to OS and preserves all analyses.
  llvm::PreservedAnalyses run(llvm::Function &F,
                              llvm::FunctionAnalysisManager &FAM);

private:
  llvm::raw_ostream &OS;
};

} // namespace clspv

#endif // _CLSPV_LIB_CROSS_LANE_LOAD_RACE_FREEDOM_ANALYSIS_H
