//	Greenplum Database
//	Copyright (C) 2018 VMware, Inc. or its affiliates.

#include "naucrates/dxl/CCostModelConfigSerializer.h"

#include "gpos/common/CAutoRef.h"

#include "gpdbcost/CCostModelParamsGPDB.h"
#include "naucrates/dxl/xml/CXMLSerializer.h"
#include "naucrates/dxl/xml/dxltokens.h"

using namespace gpdxl;
using gpos::CAutoRef;

void
CCostModelConfigSerializer::Serialize(CXMLSerializer &xml_serializer) const
{
	xml_serializer.OpenElement(
		CDXLTokens::GetDXLTokenStr(EdxltokenNamespacePrefix),
		CDXLTokens::GetDXLTokenStr(EdxltokenCostModelConfig));
	xml_serializer.AddAttribute(
		CDXLTokens::GetDXLTokenStr(EdxltokenCostModelType),
		m_cost_model->Ecmt());
	xml_serializer.AddAttribute(
		CDXLTokens::GetDXLTokenStr(EdxltokenSegmentsForCosting),
		m_cost_model->UlHosts());

	xml_serializer.OpenElement(
		CDXLTokens::GetDXLTokenStr(EdxltokenNamespacePrefix),
		CDXLTokens::GetDXLTokenStr(EdxltokenCostParams));

	// WHPG: also serialize the memory a local hash aggregate can hold its
	// groups in, which the row estimate of a two-stage aggregate depends on
	const CCostModelParamsGPDB::ECostParam rgecp[] = {
		CCostModelParamsGPDB::EcpNLJFactor,
		CCostModelParamsGPDB::EcpHashAggMemLimit};
	for (ULONG ul = 0; ul < GPOS_ARRAY_SIZE(rgecp); ul++)
	{
		ICostModelParams::SCostParam *cost_param =
			m_cost_model->GetCostModelParams()->PcpLookup(rgecp[ul]);

		xml_serializer.OpenElement(
			CDXLTokens::GetDXLTokenStr(EdxltokenNamespacePrefix),
			CDXLTokens::GetDXLTokenStr(EdxltokenCostParam));

		xml_serializer.AddAttribute(
			CDXLTokens::GetDXLTokenStr(EdxltokenName),
			m_cost_model->GetCostModelParams()->SzNameLookup(rgecp[ul]));
		xml_serializer.AddAttribute(
			CDXLTokens::GetDXLTokenStr(EdxltokenValue), cost_param->Get());
		xml_serializer.AddAttribute(
			CDXLTokens::GetDXLTokenStr(EdxltokenCostParamLowerBound),
			cost_param->GetLowerBoundVal());
		xml_serializer.AddAttribute(
			CDXLTokens::GetDXLTokenStr(EdxltokenCostParamUpperBound),
			cost_param->GetUpperBoundVal());
		xml_serializer.CloseElement(
			CDXLTokens::GetDXLTokenStr(EdxltokenNamespacePrefix),
			CDXLTokens::GetDXLTokenStr(EdxltokenCostParam));
	}

	xml_serializer.CloseElement(
		CDXLTokens::GetDXLTokenStr(EdxltokenNamespacePrefix),
		CDXLTokens::GetDXLTokenStr(EdxltokenCostParams));

	xml_serializer.CloseElement(
		CDXLTokens::GetDXLTokenStr(EdxltokenNamespacePrefix),
		CDXLTokens::GetDXLTokenStr(EdxltokenCostModelConfig));
}

CCostModelConfigSerializer::CCostModelConfigSerializer(
	const gpopt::ICostModel *cost_model)
	: m_cost_model(cost_model)
{
}
