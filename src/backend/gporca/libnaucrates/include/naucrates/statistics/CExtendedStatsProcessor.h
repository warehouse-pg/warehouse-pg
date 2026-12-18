//---------------------------------------------------------------------------
//	Greenplum Database
//	Copyright (C) 2023 VMware, Inc. or its affiliates.
//
//	@filename:
//		CExtendedStatsProcessor.h
//
//	@doc:
//		Compute extended statistics
//---------------------------------------------------------------------------
#ifndef GPNAUCRATES_CExtendedStatsProcessor_H
#define GPNAUCRATES_CExtendedStatsProcessor_H


#include "naucrates/statistics/CStatistics.h"

namespace gpnaucrates
{
class CExtendedStatsProcessor
{
public:
	// Estimate the conjuncts covered by functional-dependency extended
	// statistics; marks them as estimated and returns their combined scale
	// factor (>= 1.0)
	static CDouble ApplyCorrelatedStatsToScaleFactorFilterCalculation(
		CStatsPredConj *conjunctive_pred_stats,
		const IMDExtStatsInfo *md_statsinfo,
		UlongToIntMap *colid_to_attno_mapping, CMemoryPool *mp,
		UlongToHistogramMap *result_histograms);

	// Find the ndistinct statistics objects that cover the most of the
	// grouping columns of one source (at least two). For each, append its
	// distinct count of the covered columns to 'ndistincts' and the grouping
	// columns it leaves over to 'leftovers'; returns false if none applies
	static bool GetNDistinctCandidates(
		CMemoryPool *mp, const IMDExtStatsInfo *md_statsinfo,
		const UlongToIntMap *colid_to_attno_mapping,
		const ULongPtrArray *src_grouping_cols, CDoubleArray *ndistincts,
		ULongPtr2dArray *leftovers);
};
}  // namespace gpnaucrates

#endif	// !GPNAUCRATES_CExtendedStatsProcessor_H

// EOF
