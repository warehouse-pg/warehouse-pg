//---------------------------------------------------------------------------
//	Greenplum Database
//	Copyright 2023 VMware, Inc. or its affiliates.
//
//	@filename:
//		CExtendedStatsProcessor.cpp
//
//	@doc:
//		Statistics helper routines for processing extended statistics.
//
//		Many functions in this file are mirrored versions of functions in
//		dependencies.c and selfuncs.c. Ideally they should stay in sync.
//		Unfortunately, the duplication is necessary due ORCA's DXL abstraction
//		that by design it to be independent of backend core. In other words, we
//		do not necessarily have access to backend core functions. Hence the
//		need to mirror them here.
//---------------------------------------------------------------------------

#include "naucrates/statistics/CExtendedStatsProcessor.h"

#include "gpos/common/CBitSet.h"

#include "naucrates/md/CMDExtStatsInfo.h"
#include "naucrates/statistics/CFilterStatsProcessor.h"
#include "naucrates/statistics/CStatisticsUtils.h"
#include "naucrates/statistics/CStatsPredPoint.h"


#define STATS_MAX_DIMENSIONS 8 /* max number of attributes */

#define InvalidOid 0


using namespace gpopt;

/*
 * A functional dependency states that equal values of the determining
 * columns imply an equal value of the implied column, so only an equality
 * comparison against a non-null constant can be matched to one; a range
 * comparison on a covered column says nothing about the implied column. Every
 * constant comparison is an EsptPoint predicate, and IS NULL is represented
 * as an equality with a null constant, so both the comparison type and the
 * constant have to be checked. Mirrors the backend's
 * dependency_is_compatible_clause(), which accepts equality operators only.
 */
static BOOL
IsDependencyCapablePredicate(CStatsPred *child_pred)
{
	if (CStatsPred::EsptPoint != child_pred->GetPredStatsType())
	{
		return false;
	}

	CStatsPredPoint *point_pred = CStatsPredPoint::ConvertPredStats(child_pred);

	return CStatsPred::EstatscmptEq == point_pred->GetCmpType() &&
		   !point_pred->GetPredPoint()->GetDatum()->IsNull();
}

/*
 * A colid -> attno mapping entry is usable for extended-statistics estimation
 * only if it exists and refers to a user column. Unlike the backend, ORCA has
 * to translate its column ids back to attnos and the mapping is not
 * guaranteed to cover every column. System columns (attno <= 0) are never
 * covered by extended statistics and cannot be represented in a CBitSet; the
 * backend rejects them too (dependency_is_compatible_clause()).
 */
static BOOL
FUsableAttno(const INT *attnum)
{
	return nullptr != attnum && 0 < *attnum;
}

/*
 * choose_best_statistics
 *		Look for and return statistics with the specified 'requiredkind' which
 *		have keys that match at least two of the given attnums.  Return NULL if
 *		there's no match.
 *
 * The current selection criteria is very simple - we choose the statistics
 * object referencing the most of the requested attributes, breaking ties
 * in favor of objects with fewer keys overall.
 *
 * XXX If multiple statistics objects tie on both criteria, then which object
 * is chosen depends on the order that they appear in the stats list. Perhaps
 * further tiebreakers are needed.
 *
 * NB: This function is modified version of choose_best_statistics() in
 *     dependencies.c.
 */
CMDExtStatsInfo *
choose_best_statistics(CMemoryPool *mp,
					   CMDExtStatsInfoArray *md_statsinfo_array,
					   CBitSet *attnums,
					   CMDExtStatsInfo::Estattype requiredkind)
{
	CMDExtStatsInfo *best_match = nullptr;
	int best_num_matched = 2;						  /* goal #1: maximize */
	int best_match_keys = (STATS_MAX_DIMENSIONS + 1); /* goal #2: minimize */

	for (ULONG i = 0; i < md_statsinfo_array->Size(); i++)
	{
		CMDExtStatsInfo *info = (*md_statsinfo_array)[i];
		int num_matched;
		int numkeys;
		CBitSet *matched;

		/* skip statistics that are not of the correct type */
		if (info->GetStatKind() != requiredkind)
		{
			continue;
		}

		/* determine how many attributes of these stats can be matched to */
		matched = GPOS_NEW(mp) CBitSet(mp, *attnums);
		matched->Intersection(info->GetStatKeys());
		num_matched = matched->Size();
		matched->Release();

		/*
		 * save the actual number of keys in the stats so that we can choose
		 * the narrowest stats with the most matching keys.
		 */
		numkeys = info->GetStatKeys()->Size();

		/*
		 * Use this object when it increases the number of matched clauses or
		 * when it matches the same number of attributes but these stats have
		 * fewer keys than any previous match.
		 */
		if (num_matched > best_num_matched ||
			(num_matched == best_num_matched && numkeys < best_match_keys))
		{
			best_match = info;
			best_num_matched = num_matched;
			best_match_keys = numkeys;
		}
	}

	return best_match;
}

/*
 * dependency_implies_attribute
 *		check that the attnum matches is implied by the functional dependency
 *
 * NB: This function is modified version of dependency_implies_attribute() in
 *     dependencies.c.
 */
static bool
dependency_implies_attribute(CMDDependency *dependency, INT attnum)
{
	if (attnum == dependency->GetToAttno())
	{
		return true;
	}

	return false;
}

/*
 * dependency_is_fully_matched
 *		checks that a functional dependency is fully matched given clauses on
 *		attributes (assuming the clauses are suitable equality clauses)
 *
 * NB: This function is modified version of dependency_is_fully_matched() in
 *     dependencies.c.
 */
static bool
dependency_is_fully_matched(CMDDependency *dependency, CBitSet *attnums)
{
	/*
	 * Check that the dependency actually is fully covered by clauses. We have
	 * to translate all attribute numbers, as those are referenced
	 */
	for (ULONG j = 0; j < dependency->GetNAttributes() - 1; j++)
	{
		int attnum = *(*dependency->GetFromAttno())[j];

		if (!attnums->Get(attnum))
		{
			return false;
		}
	}

	return attnums->Get(dependency->GetToAttno());
}

/*
 * find_strongest_dependency
 *		find the strongest dependency on the attributes
 *
 * When applying functional dependencies, we start with the strongest
 * dependencies. That is, we select the dependency that:
 *
 * (a) has all attributes covered by equality clauses
 *
 * (b) has the most attributes
 *
 * (c) has the highest degree of validity
 *
 * This guarantees that we eliminate the most redundant conditions first
 * (see the comment in dependencies_clauselist_selectivity).
 *
 * NB: This function is modified version of find_strongest_dependency() in
 *     dependencies.c.
 */
static CMDDependency *
find_strongest_dependency(CMDDependencyArray *dependencies, CBitSet *attnums)
{
	ULONG i;
	CMDDependency *strongest = nullptr;

	/* number of attnums in clauses */
	ULONG nattnums = attnums->Size();

	/*
	 * Iterate over the MVDependency items and find the strongest one from the
	 * fully-matched dependencies. We do the cheap checks first, before
	 * matching it against the attnums.
	 */
	for (i = 0; i < dependencies->Size(); i++)
	{
		CMDDependency *dependency = (*dependencies)[i];

		/*
		 * Skip dependencies referencing more attributes than available
		 * clauses, as those can't be fully matched.
		 */
		if (dependency->GetNAttributes() > nattnums)
		{
			continue;
		}

		if (strongest)
		{
			/* skip dependencies on fewer attributes than the strongest. */
			if (dependency->GetNAttributes() < strongest->GetNAttributes())
			{
				continue;
			}

			/* also skip weaker dependencies when attribute count matches */
			if (strongest->GetNAttributes() == dependency->GetNAttributes() &&
				strongest->GetDegree() > dependency->GetDegree())
			{
				continue;
			}
		}

		/*
		 * this dependency is stronger, but we must still check that it's
		 * fully matched to these attnums. We perform this check last as it's
		 * slightly more expensive than the previous checks.
		 */
		if (dependency_is_fully_matched(dependency, attnums))
		{
			strongest = dependency; /* save new best match */
		}
	}

	return strongest;
}

/*
 * Selectivity of a point predicate against the attribute's histogram, computed
 * as the per-column path would: filter the histogram by the constant and
 * normalize it; the normalization reports the reciprocal of the selectivity.
 * The filtered histogram is returned through *filtered_histogram when the
 * caller wants to keep it, otherwise it is released here.
 *
 * A null histogram, or the bucketless placeholder ORCA builds when the column
 * has no pg_statistic row (e.g. after ALTER COLUMN TYPE, which drops the
 * column's statistics but keeps the dependency statistics), says nothing
 * about the column: filtering the placeholder would report a selectivity of
 * ~0 and turn "nothing is known about the column" into "no row matches".
 * Assume the default selectivity instead, as the per-column path does for a
 * column without statistics.
 */
static DOUBLE
PointPredSelectivity(CStatsPred *child_pred, const CHistogram *histogram,
					 CHistogram **filtered_histogram)
{
	if (nullptr != filtered_histogram)
	{
		*filtered_histogram = nullptr;
	}

	if (nullptr == histogram || histogram->IsEmpty() ||
		histogram->GetFrequency() < CStatistics::Epsilon)
	{
		return CHistogram::DefaultSelectivity.Get();
	}

	CStatsPredPoint *point_pred = CStatsPredPoint::ConvertPredStats(child_pred);
	CDouble clause_scale_factor(1.0);
	CHistogram *filtered = histogram->MakeHistogramFilterNormalize(
		point_pred->GetCmpType(), point_pred->GetPredPoint(),
		&clause_scale_factor);
	if (nullptr != filtered_histogram)
	{
		*filtered_histogram = filtered;
	}
	else
	{
		GPOS_DELETE(filtered);
	}

	return 1.0 / clause_scale_factor.Get();
}

/*
 * The first dependency-capable clause on attribute 'attnum', with its column
 * id in *colid; nullptr when the attribute has none left (clauses other
 * statistics already estimated do not count, as in the pre-processing loop of
 * the caller).
 */
static CStatsPred *
FirstClauseOnAttribute(INT attnum, CStatsPredConj *conjunctive_pred_stats,
					   UlongToIntMap *colid_to_attno_mapping, ULONG *colid)
{
	for (ULONG ul = 0; ul < conjunctive_pred_stats->GetNumPreds(); ul++)
	{
		CStatsPred *child_pred = conjunctive_pred_stats->GetPredStats(ul);
		if (child_pred->IsAlreadyUsedInScaleFactorEstimation() ||
			!IsDependencyCapablePredicate(child_pred))
		{
			continue;
		}
		ULONG pred_colid = child_pred->GetColId();
		INT *pred_attnum = colid_to_attno_mapping->Find(&pred_colid);
		if (!FUsableAttno(pred_attnum) || *pred_attnum != attnum)
		{
			continue;
		}
		*colid = pred_colid;
		return child_pred;
	}
	return nullptr;
}

/* the dependencies applied by one call, owned by the statistics object */
using CMDDependencyPtrArray = CDynamicPtrArray<CMDDependency, CleanupNULL>;

//---------------------------------------------------------------------------
//	@function:
//		CExtendedStatsProcessor::ApplyCorrelatedStatsToScaleFactorFilterCalculation
//
//	@doc:
//		ORCA counterpart of dependencies_clauselist_selectivity() in
//		dependencies.c. Picks the functional-dependency statistics object that
//		covers the most equality conjuncts and, for each applicable dependency
//		(a,b => c), estimates the conjunct on the implied column c against its
//		histogram and folds it into the combined estimate as
//
//		    P(a,b,c) = f * min(P(a,b), P(c)) + (1-f) * P(a,b) * P(c)
//
//		where f is the dependency's degree of validity: in the fraction f of
//		the rows where the dependency holds, c is fully determined by a,b and
//		the conjunct on c can filter at most what the less selective side
//		already filters; in the remaining rows c is treated as independent.
//		The result never exceeds P(c), which P(a,b) * (f + (1-f) * P(c)) does
//		when the implying clauses are less selective than the implied one.
//		The conjunct on c is marked as estimated so the per-column path does
//		not count it again, and c's histogram in result_histograms is replaced
//		by the filtered one. The conjuncts on the determining columns are left
//		to the per-column path.
//
//		Returns the resulting scale factor, i.e. the reciprocal of the product
//		of the implied attributes' conditional probabilities P(c|a,b) (>= 1.0;
//		exactly 1.0 when no dependency applies). The caller multiplies it into
//		the filter's scale factor outside the multi-column damping: the
//		conditional probabilities already encode the measured correlation
//		between the covered columns, which is what the damping approximates
//		for columns without such statistics.
//
//		As in dependencies.c, the applicable dependencies are first collected,
//		strongest first, each round removing the implied attribute from the
//		candidates, and then applied in reverse order: for a chain a => b => c
//		the b => c dependency is collected first and must see P(b|a), not
//		P(b), so a => b has to be applied before it.
//
//---------------------------------------------------------------------------
CDouble
CExtendedStatsProcessor::ApplyCorrelatedStatsToScaleFactorFilterCalculation(
	CStatsPredConj *conjunctive_pred_stats, const IMDExtStatsInfo *md_statsinfo,
	UlongToIntMap *colid_to_attno_mapping, CMemoryPool *mp,
	UlongToHistogramMap *result_histograms)
{
	if (!md_statsinfo || md_statsinfo->GetExtStatInfoArray()->Size() == 0)
	{
		return CDouble(1.0);
	}

	DOUBLE dependency_scale_factor = 1.0;
	CMDExtStatsInfo *stat;
	CMDDependencyArray *dependencies;

	CBitSet *clauses_attnums = GPOS_NEW(mp) CBitSet(mp);

	/* attnums whose clause has been estimated through a dependency */
	CBitSet *estimated_attnums = GPOS_NEW(mp) CBitSet(mp);

	/*
	 * Pre-process the clauses list to extract the attnums seen in each item.
	 * We need to determine if there's any clauses which will be useful for
	 * dependency selectivity estimations. Along the way we'll record all of
	 * the attnums for each clause in a list which we'll reference later so we
	 * don't need to repeat the same work again. We'll also keep track of all
	 * attnums seen.
	 *
	 * We also skip clauses that we already estimated using different types of
	 * statistics (we treat them as incompatible).
	 */
	for (ULONG ul = 0; ul < conjunctive_pred_stats->GetNumPreds(); ul++)
	{
		CStatsPred *child_pred = conjunctive_pred_stats->GetPredStats(ul);
		if (!child_pred->IsAlreadyUsedInScaleFactorEstimation() &&
			IsDependencyCapablePredicate(child_pred))
		{
			ULONG colid = child_pred->GetColId();
			INT *attnum = colid_to_attno_mapping->Find(&colid);
			if (!FUsableAttno(attnum))
			{
				/*
				 * Skip such clauses; they fall back to the independence
				 * assumption.
				 */
				continue;
			}
			clauses_attnums->ExchangeSet(*attnum);
		}
	}

	/*
	 * If there's not at least two distinct attnums then reject the whole list
	 * of clauses.
	 */
	if (clauses_attnums->Size() < 2)
	{
		clauses_attnums->Release();
		estimated_attnums->Release();
		return CDouble(1.0);
	}

	/* find the best suited statistics object for these attnums */
	stat = choose_best_statistics(mp, md_statsinfo->GetExtStatInfoArray(),
								  clauses_attnums,
								  CMDExtStatsInfo::EstatDependencies);

	if (!stat)
	{
		clauses_attnums->Release();
		estimated_attnums->Release();
		return CDouble(1.0);
	}

	const COptCtxt *poctxt = COptCtxt::PoctxtFromTLS();
	CMDAccessor *md_accessor = poctxt->Pmda();

	CMDIdGPDB *pmdid =
		GPOS_NEW(mp) CMDIdGPDB(IMDId::EmdidExtStats, stat->GetStatOid());
	const IMDExtStats *extstats = md_accessor->RetrieveExtStats(pmdid);
	pmdid->Release();

	/* load the dependency items stored in the statistics object */
	dependencies = extstats->GetDependencies();

	/*
	 * Collect the applicable dependencies, widest/strongest first. Each round
	 * removes the implied attribute from the candidates so that no later
	 * dependency implies it again, as dependencies_clauselist_selectivity()
	 * does. They are applied further below in reverse order: for a chain
	 * a => b => c the b => c dependency is collected first (collecting a => b
	 * first would remove b and leave b => c unmatched) and must be applied
	 * after a => b has turned P(b) into P(b|a).
	 */
	CMDDependencyPtrArray *applied = GPOS_NEW(mp) CMDDependencyPtrArray(mp);
	while (true)
	{
		CMDDependency *dependency =
			find_strongest_dependency(dependencies, clauses_attnums);
		if (nullptr == dependency)
		{
			break;
		}
		applied->Append(dependency);
		clauses_attnums->ExchangeClear(dependency->GetToAttno());
	}

	/*
	 * selectivity of each attribute the applied dependencies mention, keyed
	 * by attnum: its own at first, the conditional one once a dependency
	 * implying it has been applied
	 */
	UlongToDoubleMap *attr_sel = GPOS_NEW(mp) UlongToDoubleMap(mp);

	/*
	 * Estimate the clause on each implied attribute on its own and record
	 * P(c) in attr_sel. The clause is marked as estimated so that the
	 * per-column path does not count it again, and the attribute's histogram
	 * in result_histograms is replaced by the filtered one so that downstream
	 * operators see its post-filter distribution.
	 */
	for (ULONG i = 0; i < applied->Size(); i++)
	{
		CMDDependency *dependency = (*applied)[i];
		INT implied_attnum = dependency->GetToAttno();
		BOOL first = true;

		for (ULONG ul = 0; ul < conjunctive_pred_stats->GetNumPreds(); ul++)
		{
			CStatsPred *child_pred = conjunctive_pred_stats->GetPredStats(ul);

			/*
			 * Skip incompatible clauses, and ones we've already estimated on.
			 */
			if (child_pred->IsAlreadyUsedInScaleFactorEstimation() ||
				!IsDependencyCapablePredicate(child_pred))
			{
				continue;
			}

			ULONG colid = child_pred->GetColId();
			INT *attnum = colid_to_attno_mapping->Find(&colid);
			if (!FUsableAttno(attnum) ||
				!dependency_implies_attribute(dependency, *attnum))
			{
				continue;
			}

			if (!first)
			{
				/*
				 * A further equality clause on the implied attribute. If the
				 * attribute was estimated through the dependency, the first
				 * clause has already fixed its value and selectivity: with the
				 * same constant this one filters nothing more, with a
				 * different constant no row matches at all, so it must not be
				 * counted again by the per-column path. If the dependency was
				 * given up for the attribute instead, the clause stays with
				 * the per-column path like the first one.
				 */
				if (estimated_attnums->Get(implied_attnum))
				{
					child_pred->SetEstimated();
				}
				continue;
			}
			first = false;

			const CHistogram *histogram = result_histograms->Find(&colid);
			if (nullptr == histogram)
			{
				/*
				 * No histogram to estimate the implied clause with; give up
				 * on the dependency for this attribute: the attribute is not
				 * added to estimated_attnums, which makes the application
				 * loops below skip the dependency. The clause stays
				 * unestimated here and is later given the default selectivity
				 * by the regular per-column path (see
				 * MakeHistHashMapConjFilter()). The attribute may still get an
				 * attr_sel entry below if it implies another dependency.
				 */
				continue;
			}

			CHistogram *filtered_histogram = nullptr;
			DOUBLE implied_sel = PointPredSelectivity(child_pred, histogram,
													  &filtered_histogram);
			if (nullptr != filtered_histogram)
			{
				/* replacing the entry releases 'histogram'; don't use it below */
				CStatisticsUtils::AddHistogram(mp, colid, filtered_histogram,
											   result_histograms,
											   true /* replace_old */);
				GPOS_DELETE(filtered_histogram);
			}

			/* mark this one as done, so we don't touch it again. */
			child_pred->SetEstimated();
			estimated_attnums->ExchangeSet(implied_attnum);
			attr_sel->Insert(GPOS_NEW(mp) ULONG((ULONG) implied_attnum),
							 GPOS_NEW(mp) CDouble(implied_sel));
		}
	}

	/*
	 * P(a) of the implying attributes that no dependency implies: the first
	 * dependency-capable clause on the attribute, estimated against its
	 * histogram in result_histograms, which the per-column path has not
	 * filtered yet at this point. The clause itself is left to the per-column
	 * path. Implying attributes that another dependency implies already have
	 * their entry from the loop above.
	 */
	for (ULONG i = 0; i < applied->Size(); i++)
	{
		CMDDependency *dependency = (*applied)[i];

		for (ULONG j = 0; j < dependency->GetNAttributes() - 1; j++)
		{
			INT from_attnum = *(*dependency->GetFromAttno())[j];
			ULONG key = (ULONG) from_attnum;
			ULONG colid = gpos::ulong_max;

			if (nullptr != attr_sel->Find(&key))
			{
				continue;
			}
			CStatsPred *child_pred =
				FirstClauseOnAttribute(from_attnum, conjunctive_pred_stats,
									   colid_to_attno_mapping, &colid);
			if (nullptr == child_pred)
			{
				continue;
			}
			attr_sel->Insert(
				GPOS_NEW(mp) ULONG(key),
				GPOS_NEW(mp) CDouble(PointPredSelectivity(
					child_pred, result_histograms->Find(&colid), nullptr)));
		}
	}

	/*
	 * Apply the dependencies in reverse collection order, replacing the
	 * implied attribute's selectivity P(b) by the conditional probability of
	 * the implied attribute given the implying ones, P(b|a) = P(a,b) / P(a)
	 * with
	 *
	 * P(a,b) = f * min(P(a), P(b)) + (1-f) * P(a) * P(b)
	 *
	 * where 'f' is the degree of validity of the dependency, so
	 *
	 * P(b|a) = f + (1-f) * P(b)                  when P(a) <= P(b)
	 * P(b|a) = f * P(b) / P(a) + (1-f) * P(b)    otherwise.
	 *
	 * P(a) is the product of the implying attributes' current entries, so an
	 * attribute implied by a dependency applied earlier in this loop
	 * contributes its conditional probability (a chain a => b => c yields
	 * P(c|b) * P(b|a)). With f = 1 and P(a) <= P(b) the implied clause is
	 * fully redundant and the conditional is 1, with f = 0 it degenerates to
	 * the independence assumption. The conditional is a probability; clamp it
	 * so that rounding cannot push it past 1 and yield a scale factor below
	 * 1.
	 */
	for (ULONG i = applied->Size(); i > 0; i--)
	{
		CMDDependency *dependency = (*applied)[i - 1];
		ULONG implied_key = (ULONG) dependency->GetToAttno();
		if (!estimated_attnums->Get(dependency->GetToAttno()))
		{
			/* given up above: the implied attribute has no histogram */
			continue;
		}
		DOUBLE implied_sel = attr_sel->Find(&implied_key)->Get();

		DOUBLE implying_sel = 1.0;
		for (ULONG j = 0; j < dependency->GetNAttributes() - 1; j++)
		{
			ULONG key = (ULONG) * (*dependency->GetFromAttno())[j];
			CDouble *sel = attr_sel->Find(&key);
			if (nullptr != sel)
			{
				implying_sel *= sel->Get();
			}
		}

		DOUBLE degree = dependency->GetDegree().Get();
		DOUBLE conditional_sel;
		if (implying_sel <= implied_sel)
		{
			conditional_sel = degree + (1.0 - degree) * implied_sel;
		}
		else
		{
			conditional_sel = degree * implied_sel / implying_sel +
							  (1.0 - degree) * implied_sel;
		}
		conditional_sel = std::min(1.0, conditional_sel);
		attr_sel->Replace(&implied_key, GPOS_NEW(mp) CDouble(conditional_sel));
	}

	/*
	 * The per-column path estimates the implying clauses, so what this
	 * function contributes is the product of the conditional probabilities of
	 * the implied attributes; in scale-factor space that is a division by it.
	 * Every implied attribute belongs to exactly one applied dependency. An
	 * implied attribute given up above is left to the per-column path, even
	 * if it has an attr_sel entry as the implying attribute of another
	 * dependency.
	 */
	for (ULONG i = 0; i < applied->Size(); i++)
	{
		INT implied_attnum = (*applied)[i]->GetToAttno();
		if (estimated_attnums->Get(implied_attnum))
		{
			ULONG implied_key = (ULONG) implied_attnum;
			dependency_scale_factor *= 1.0 / attr_sel->Find(&implied_key)->Get();
		}
	}
	GPOS_ASSERT(1.0 <= dependency_scale_factor);

	applied->Release();
	clauses_attnums->Release();
	estimated_attnums->Release();
	attr_sel->Release();

	return CDouble(dependency_scale_factor);
}

//---------------------------------------------------------------------------
//	@function:
//		CExtendedStatsProcessor::ApplyCorrelatedStatsToNDistinctCalculation
//
//	@doc:
//		This function is essentially an ORCA version of the selfuncs.c
//		function estimate_multivariate_ndistinct(). It determines the most
//		suitable extended statistic to apply and calculate ndistinct.
//---------------------------------------------------------------------------
bool
CExtendedStatsProcessor::ApplyCorrelatedStatsToNDistinctCalculation(
	CMemoryPool *mp, const IMDExtStatsInfo *md_statsinfo,
	const UlongToIntMap *colid_to_attno_mapping,
	ULongPtrArray *&src_grouping_cols, DOUBLE *ndistinct)
{
	int nmatches;
	OID statOid = InvalidOid;
	const IMDExtStats *stats;
	CBitSet *attnums = nullptr;
	CBitSet *matched = nullptr;

	/* bail out immediately if the table has no extended statistics */
	if (!md_statsinfo || !colid_to_attno_mapping)
	{
		return false;
	}

	attnums = GPOS_NEW(mp) CBitSet(mp);
	for (ULONG ul = 0; ul < src_grouping_cols->Size(); ul++)
	{
		ULONG colid = *(*src_grouping_cols)[ul];

		INT *attnum = colid_to_attno_mapping->Find(&colid);
		if (nullptr == attnum)
		{
			/* no colid -> attno mapping; extended stats are unusable */
			attnums->Release();
			return false;
		}
		if (0 >= *attnum)
		{
			/*
			 * System column: extended statistics never cover it and CBitSet
			 * cannot represent it. Skip just this column; it never enters
			 * 'attnums', so it stays unmatched below and is kept for the
			 * regular per-column ndistinct path.
			 */
			continue;
		}
		attnums->ExchangeSet(*attnum);
	}

	/* look for the ndistinct statistics matching the most vars */
	nmatches = 1; /* we require at least two matches */

	CMDExtStatsInfoArray *md_statsinfo_array =
		md_statsinfo->GetExtStatInfoArray();
	for (ULONG ul = 0; ul < md_statsinfo_array->Size(); ul++)
	{
		CMDExtStatsInfo *info = (*md_statsinfo_array)[ul];
		CBitSet *shared = GPOS_NEW(mp) CBitSet(mp, *attnums);
		int nshared;

		/* skip statistics of other kinds */
		if (info->GetStatKind() != CMDExtStatsInfo::EstatNDistinct)
		{
			shared->Release();
			continue;
		}

		/* compute attnums shared by the vars and the statistics object */
		shared->Intersection(info->GetStatKeys());
		nshared = shared->Size();

		/*
		 * Does this statistics object match more columns than the currently
		 * best object?  If so, use this one instead.
		 *
		 * XXX This should break ties using name of the object, or something
		 * like that, to make the outcome stable.
		 */
		if (nshared > nmatches)
		{
			CRefCount::SafeRelease(matched);

			statOid = info->GetStatOid();
			nmatches = nshared;
			matched = shared;
		}
		else
		{
			shared->Release();
		}
	}

	/* No match? */
	if (statOid == InvalidOid)
	{
		CRefCount::SafeRelease(matched);
		attnums->Release();
		return false;
	}

	const COptCtxt *poctxt = COptCtxt::PoctxtFromTLS();
	CMDAccessor *md_accessor = poctxt->Pmda();

	CMDIdGPDB *pmdid = GPOS_NEW(mp) CMDIdGPDB(IMDId::EmdidExtStats, statOid);
	stats = md_accessor->RetrieveExtStats(pmdid);
	pmdid->Release();

	/*
	 * If we have a match, search it for the specific item that matches (there
	 * must be one), and construct the output values.
	 */
	if (stats)
	{
		CMDNDistinct *item = nullptr;

		/* Find the specific item that exactly matches the combination */
		for (ULONG i = 0; i < stats->GetNDistinctList()->Size(); i++)
		{
			CMDNDistinct *tmpitem = (*stats->GetNDistinctList())[i];

			if (tmpitem->GetAttrs()->Equals(matched))
			{
				item = tmpitem;
				break;
			}
		}

		if (nullptr == item)
		{
			/* there should be an item for every attribute combination */
			matched->Release();
			attnums->Release();
			return false;
		}

		/* Form the output varinfo list, keeping only unmatched ones */
		ULongPtrArray *new_src_grouping_cols = GPOS_NEW(mp) ULongPtrArray(mp);
		for (ULONG ul = 0; ul < src_grouping_cols->Size(); ul++)
		{
			ULONG colid = *(*src_grouping_cols)[ul];

			INT *attnum = colid_to_attno_mapping->Find(&colid);
			/* a system column never entered 'attnums', so it stays unmatched */
			if (!FUsableAttno(attnum) || !matched->Get(*attnum))
			{
				new_src_grouping_cols->Append(GPOS_NEW(mp) ULONG(colid));
			}
		}
		src_grouping_cols->Release();
		src_grouping_cols = new_src_grouping_cols;

		matched->Release();
		attnums->Release();

		*ndistinct = item->GetNDistinct().Get();
		return true;
	}

	matched->Release();

	attnums->Release();
	return false;
}
