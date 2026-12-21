import Link from "next/link";
import { Card, EmptyState, NotConfigured, PageHeader, StatusBadge, TableWrap, btnCls, btnGhostCls, inputCls, labelCls, tdCls, thCls } from "@/components/ui";
import DateInput from "@/components/DateInput";
import SubmitButton from "@/components/SubmitButton";
import ItemsRows from "@/components/ItemsRows";
import ImportAllocation from "@/components/ImportAllocation";
import ImportConsumptionReport from "@/components/ImportConsumptionReport";
import NoBusinessLineNotice from "@/components/NoBusinessLineNotice";
import {
  createAllocationAction,
  createConsumptionReportAction,
  importAllocationAction,
  importConsumptionReportAction,
  setConsumptionReportStatusAction,
} from "@/lib/actions";
import { getBusinessLineContext } from "@/lib/business-lines";
import { buildProductCodeMap, getCurrentProfile, listAllocations, listBatchesForSales, listConsumptionReports, listPartners, listProductCodes, listProducts } from "@/lib/queries";
import { formatDate } from "@/lib/format";
import { BUSINESS_LINE_LABELS, isReadOnlyRole } from "@/lib/types";

export const dynamic = "force-dynamic";

export default async function PartnerConsumptionPage({
  searchParams,
}: {
  searchParams: { ok?: string; error?: string };
}) {
  // P2: báo cáo + phiếu phân bổ + sản phẩm lọc theo ngành đang làm việc.
  const ctx = await getBusinessLineContext();
  const lineFilter = ctx.mode === "LINE" ? ctx.lineId : ctx.mode === "NONE" ? null : undefined;
  const [reports, allocations, partners, products, batchStock, productCodes, profile] = await Promise.all([
    listConsumptionReports(lineFilter),
    listAllocations(lineFilter),
    listPartners(),
    listProducts(lineFilter),
    listBatchesForSales(),
    listProductCodes(),
    getCurrentProfile(),
  ]);
  const lineLabelById = new Map(ctx.lines.map((l) => [l.id, BUSINESS_LINE_LABELS[l.code]]));
  const readOnly = isReadOnlyRole(profile.data?.role);
  const codeMap = buildProductCodeMap(products.data, productCodes.data);
  const configured = reports.configured;
  const partnerName = new Map(partners.data.map((p) => [p.id, p.name]));
  const partnerOptions = partners.data.map((p) => ({ value: p.id, label: p.name }));
  const productOptions = products.data.map((p) => ({ value: p.id, label: `${p.sku} — ${p.name}` }));
  const reportOptions = reports.data.map((r) => ({
    value: r.id,
    label: `${r.doc_code} — ${partnerName.get(r.partner_id) ?? ""} (${formatDate(r.period_from)} → ${formatDate(r.period_to)})`,
  }));
  const partnerBatches = Array.from(
    new Map(
      batchStock.data
        .filter((r) => r.location_kind === "PARTNER_VIRTUAL")
        .map((r) => [r.batch_id, r])
    ).values()
  );
  // Tất cả dòng lô tại kho đối tác (không gộp theo lô — một lô có thể nằm
  // ở kho của nhiều đối tác cùng lúc) cho import phân bổ.
  const partnerBatchRows = batchStock.data
    .filter((r) => r.location_kind === "PARTNER_VIRTUAL")
    .map((r) => ({
      batch_id: r.batch_id,
      batch_code: r.batch_code,
      product_id: r.product_id,
      product_name: r.product_name,
      location_name: r.location_name,
      partner_id: r.partner_id,
      qty: Number(r.qty),
    }));
  const reportOptionsData = reports.data.map((r) => ({
    id: r.id,
    doc_code: r.doc_code,
    partner_id: r.partner_id,
    period_from: r.period_from ?? null,
    period_to: r.period_to ?? null,
  }));
  const batchOptions = partnerBatches.map((r) => ({
    value: r.batch_id,
    label: `${r.batch_code} — ${r.product_name} · tại ${r.location_name}`,
  }));

  return (
    <>
      <PageHeader
        title="Tiêu thụ của đối tác & Chia hàng đã bán"
        description="Quy trình: đối tác báo đã bán (BT) → chia số hàng đã bán cho từng lô, ghi rõ mua đứt hay ký gửi (PB) → phiếu bán hàng (BH/KG) → hoá đơn GTGT. Chia hàng phải làm TRƯỚC khi xuất hoá đơn, và mỗi số lượng chỉ xuất hoá đơn đúng một lần."
      />
      {!configured && <NotConfigured />}
      {ctx.mode === "NONE" && <NoBusinessLineNotice />}
      {ctx.mode !== "NONE" && searchParams.ok && <p className="mb-4 rounded-md bg-green-50 px-3 py-2 text-sm text-green-700">Đã lưu thành công.</p>}
      {searchParams.error && <p role="alert" className="mb-4 rounded-md bg-red-50 px-3 py-2 text-sm text-red-700">{searchParams.error}</p>}
      {ctx.mode === "NONE" ? null : (
      <div className="space-y-8">
        <section className="space-y-4">
          {!readOnly && (
          <>
          <Card title="Báo cáo đối tác đã bán (BT)">
            <form action={createConsumptionReportAction} className="space-y-4">
              <div className="grid gap-3 md:grid-cols-3">
                <div><label className={labelCls}>Đối tác *</label>
                  <select name="partner_id" required className={inputCls}><option value="">— Chọn —</option>{partnerOptions.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}</select></div>
                <div><label className={labelCls}>Từ ngày *</label><DateInput name="period_from" required className={inputCls} /></div>
                <div><label className={labelCls}>Đến ngày *</label><DateInput name="period_to" required className={inputCls} /></div>
              </div>
              {/* P2: báo cáo thuộc ngành đang làm việc; ALL thì chọn rõ. */}
              {ctx.mode === "LINE" ? (
                <input type="hidden" name="business_line" value={ctx.code ?? ""} />
              ) : (
                <div>
                  <label className={labelCls}>Ngành hàng *</label>
                  <select name="business_line" required className={inputCls} defaultValue={ctx.lines[0]?.code ?? ""}>
                    {ctx.lines.map((l) => (
                      <option key={l.id} value={l.code}>{BUSINESS_LINE_LABELS[l.code]}</option>
                    ))}
                  </select>
                </div>
              )}
              <ItemsRows codeMap={codeMap} fields={[
                { name: "product_id", label: "Sản phẩm", type: "select", options: productOptions },
                { name: "qty_consumed", label: "Số lượng đã tiêu thụ", type: "number" },
              ]} initialRows={2} />
              <SubmitButton className={btnCls}>Tạo báo cáo nháp</SubmitButton>
            </form>
          </Card>
          <Card title="Nhập từ Excel (BT)">
            <ImportConsumptionReport partners={partners.data} products={products.data.map((p) => ({ id: p.id, sku: p.sku, name: p.name }))} codes={productCodes.data.map((c) => ({ code: c.code, product_id: c.product_id }))} action={importConsumptionReportAction} />
          </Card>
          </>
          )}
          {reports.data.length === 0 ? <EmptyState message="Chưa có báo cáo tiêu thụ." /> : (
            <TableWrap>
              <thead><tr><th className={thCls}>Mã</th><th className={thCls}>Đối tác</th><th className={thCls}>Ngành</th><th className={thCls}>Kỳ</th><th className={thCls}>Trạng thái</th><th className={thCls}></th></tr></thead>
              <tbody>
                {reports.data.map((r) => (
                  <tr key={r.id} className="border-t border-sand-soft">
                    <td className={`${tdCls} font-mono text-xs`}>{r.doc_code}</td>
                    <td className={tdCls}>{partnerName.get(r.partner_id) ?? "—"}</td>
                    <td className={tdCls}>{lineLabelById.get(r.business_line_id) ?? "—"}</td>
                    <td className={tdCls}>{formatDate(r.period_from)} → {formatDate(r.period_to)}</td>
                    <td className={tdCls}><StatusBadge status={r.status} /></td>
                    <td className={tdCls}>
                      {r.status === "DRAFT" && !readOnly && (
                        <form action={setConsumptionReportStatusAction}>
                          <input type="hidden" name="id" value={r.id} />
                          <input type="hidden" name="status" value="CONFIRMED" />
                          <SubmitButton className={btnGhostCls}>Xác nhận báo cáo</SubmitButton>
                        </form>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </TableWrap>
          )}
        </section>

        <section className="space-y-4">
          {!readOnly && (
          <>
          <Card title="Phiếu chia hàng đã bán cho từng lô (PB)">
            <form action={createAllocationAction} className="space-y-4">
              <div className="grid gap-3 md:grid-cols-2">
                <div><label className={labelCls}>Đối tác *</label>
                  <select name="partner_id" required className={inputCls}><option value="">— Chọn —</option>{partnerOptions.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}</select></div>
                <div><label className={labelCls}>Báo cáo tiêu thụ (không bắt buộc)</label>
                  <select name="report_id" className={inputCls}><option value="">— Không —</option>{reportOptions.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}</select></div>
              </div>
              {/* P2: phiếu phân bổ thuộc ngành đang làm việc; ALL thì chọn rõ. */}
              {ctx.mode === "LINE" ? (
                <input type="hidden" name="business_line" value={ctx.code ?? ""} />
              ) : (
                <div>
                  <label className={labelCls}>Ngành hàng *</label>
                  <select name="business_line" required className={inputCls} defaultValue={ctx.lines[0]?.code ?? ""}>
                    {ctx.lines.map((l) => (
                      <option key={l.id} value={l.code}>{BUSINESS_LINE_LABELS[l.code]}</option>
                    ))}
                  </select>
                </div>
              )}
              <ItemsRows codeMap={codeMap} fields={[
                { name: "product_id", label: "Sản phẩm", type: "select", options: productOptions },
                { name: "batch_id", label: "Lô tại đối tác", type: "select", options: batchOptions },
                { name: "nature", label: "Nguồn hàng", type: "select", options: [
                  { value: "PURCHASED", label: "Mua đứt (PURCHASED)" },
                  { value: "CONSIGNED", label: "Ký gửi (CONSIGNED)" },
                ] },
                { name: "qty", label: "Số lượng", type: "number" },
                { name: "unit_price", label: "Đơn giá (₫)", type: "number", step: "1000" },
              ]} initialRows={2} />
              <p className="text-xs text-sand-muted">Khi xác nhận, hệ thống kiểm tra 3 điều: không chia quá số đối tác đã báo bán, không vượt số hàng đã giao cho từng loại (mua đứt/ký gửi), và lô phải còn đủ hàng ở đối tác.</p>
              <SubmitButton className={btnCls}>Tạo phiếu phân bổ nháp</SubmitButton>
            </form>
          </Card>
          <Card title="Nhập từ Excel (PB)">
            <ImportAllocation partners={partners.data} products={products.data.map((p) => ({ id: p.id, sku: p.sku, name: p.name }))} codes={productCodes.data.map((c) => ({ code: c.code, product_id: c.product_id }))} partnerBatches={partnerBatchRows} reports={reportOptionsData} action={importAllocationAction} />
          </Card>
          </>
          )}
          {allocations.data.length === 0 ? <EmptyState message="Chưa có phiếu phân bổ." /> : (
            <TableWrap>
              <thead><tr><th className={thCls}>Mã</th><th className={thCls}>Đối tác</th><th className={thCls}>Ngành</th><th className={thCls}>Ngày</th><th className={thCls}>Trạng thái</th><th className={thCls}></th></tr></thead>
              <tbody>
                {allocations.data.map((a) => (
                  <tr key={a.id} className="border-t border-sand-soft">
                    <td className={`${tdCls} font-mono text-xs`}>{a.doc_code}</td>
                    <td className={tdCls}>{partnerName.get(a.partner_id) ?? "—"}</td>
                    <td className={tdCls}>{lineLabelById.get(a.business_line_id) ?? "—"}</td>
                    <td className={tdCls}>{formatDate(a.alloc_date)}</td>
                    <td className={tdCls}><StatusBadge status={a.status} /></td>
                    <td className={tdCls}>
                      <Link href={`/partner-consumption/allocations/${a.id}`} className="text-blue-600 hover:underline text-sm">Mở</Link>
                    </td>
                  </tr>
                ))}
              </tbody>
            </TableWrap>
          )}
        </section>
      </div>
      )}
    </>
  );
}
