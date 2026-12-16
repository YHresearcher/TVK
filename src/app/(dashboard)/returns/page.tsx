import { Card, EmptyState, NotConfigured, PageHeader, StatusBadge, TableWrap, btnCls, btnGhostCls, inputCls, labelCls, tdCls, thCls } from "@/components/ui";
import SubmitButton from "@/components/SubmitButton";
import ReturnFields from "./ReturnFields";
import ExportExcelButton from "@/components/ExportExcelButton";
import NoBusinessLineNotice from "@/components/NoBusinessLineNotice";
import { confirmReturnAction, createReturnAction } from "@/lib/actions";
import { getBusinessLineContext } from "@/lib/business-lines";
import { getCurrentProfile, listBatchesForSales, listPartners, listReturnDocuments, listReturnSaleLines, listSuppliers } from "@/lib/queries";
import { formatDate } from "@/lib/format";
import { BUSINESS_LINE_LABELS, OWNERSHIP_LABELS, RETURN_KIND_LABELS, STATUS_LABELS } from "@/lib/types";

export const dynamic = "force-dynamic";

export default async function ReturnsPage({
  searchParams,
}: {
  searchParams: { ok?: string; error?: string };
}) {
  // P2: phiếu trả lọc theo ngành đang làm việc.
  const ctx = await getBusinessLineContext();
  const lineFilter = ctx.mode === "LINE" ? ctx.lineId : ctx.mode === "NONE" ? null : undefined;
  const [docs, batchStock, partners, suppliers, profile, saleLines] = await Promise.all([
    listReturnDocuments(lineFilter),
    listBatchesForSales(lineFilter),
    listPartners(),
    listSuppliers(),
    getCurrentProfile(),
    listReturnSaleLines(lineFilter),
  ]);
  const lineLabelById = new Map(ctx.lines.map((l) => [l.id, BUSINESS_LINE_LABELS[l.code]]));
  const configured = docs.configured;
  const canReturn = ["OWNER", "WAREHOUSE"].includes(profile.data?.role ?? "");
  const partnerName = new Map(partners.data.map((p) => [p.id, p.name]));
  const supplierName = new Map(suppliers.data.map((s) => [s.id, s.name]));
  const returnRows = docs.data.map((d) => ({
    "Mã": d.doc_code,
    "Loại": RETURN_KIND_LABELS[d.return_kind] ?? d.return_kind,
    "Bên liên quan": d.partner_id ? partnerName.get(d.partner_id) ?? "—" : d.supplier_id ? supplierName.get(d.supplier_id) ?? "—" : "—",
    "Ngày": formatDate(d.return_date),
    "Trạng thái": STATUS_LABELS[d.status] ?? d.status,
  }));
  const partnerOptions = partners.data.map((p) => ({ value: p.id, label: p.name }));
  const supplierOptions = suppliers.data.map((s) => ({ value: s.id, label: s.name }));
  const allBatches = Array.from(new Map(batchStock.data.map((r) => [r.batch_id, r])).values());
  const batchOptions = allBatches.map((r) => ({
    value: r.batch_id,
    label: `${r.batch_code} — ${r.product_name} · ${OWNERSHIP_LABELS[r.ownership] ?? r.ownership} · tại ${r.location_name}`,
  }));

  return (
    <>
      <PageHeader
        title="Trả hàng & bảo hành (TH)"
        description="Chọn đúng lô hoặc dòng bán gốc. Khi xác nhận, hệ thống ghi lại hàng trả và giảm công nợ liên quan. Nếu đã thanh toán, nhờ Kế toán xử lý hoàn tiền trước."
      />
      {!configured && <NotConfigured />}
      {ctx.mode === "NONE" && <NoBusinessLineNotice />}
      {ctx.mode !== "NONE" && searchParams.ok && <p className="mb-4 rounded-md bg-green-50 px-3 py-2 text-sm text-green-700">Đã lưu thành công.</p>}
      {searchParams.error && <p role="alert" className="mb-4 text-sm text-red-700">{searchParams.error}</p>}
      {ctx.mode === "NONE" ? null : (
      <div className="space-y-6">
        {canReturn && (
        <Card title="Phiếu trả hàng mới">
          <form action={createReturnAction} className="space-y-4">
            <ReturnFields batches={batchOptions} partners={partnerOptions} suppliers={supplierOptions}
              sales={saleLines.data.map((line) => ({
                value: line.sales_line_id,
                label: `${line.doc_code} · ${line.batch_code} · ${line.product_name} · Đã bán ${line.sold_qty}`,
              }))}
            />
            {/* P2: phiếu trả thuộc ngành đang làm việc; ALL thì chọn rõ. */}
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
            <p className="text-xs text-sand-muted">Vị trí được tự động xác định: khách trả vào kho TVK đầu tiên, đối tác trả thì hàng chuyển từ kho của đối tác về Kho TVK, trả nhà cung cấp xuất khỏi hệ thống từ Kho TVK.</p>
            <SubmitButton className={btnCls}>Tạo phiếu trả nháp</SubmitButton>
          </form>
        </Card>
        )}

        <div className="mb-3 flex items-center justify-between">
          <h2 className="text-sm font-semibold text-sand-ink">Phiếu trả hàng</h2>
          {docs.data.length > 0 && <ExportExcelButton filename="phieu-tra-hang.xlsx" rows={returnRows} />}
        </div>
        {docs.data.length === 0 ? <EmptyState message="Chưa có phiếu trả hàng." /> : (
          <TableWrap>
            <thead><tr><th className={thCls}>Mã</th><th className={thCls}>Loại</th><th className={thCls}>Ngành</th><th className={thCls}>Bên liên quan</th><th className={thCls}>Ngày</th><th className={thCls}>Trạng thái</th><th className={thCls}></th></tr></thead>
            <tbody>
              {docs.data.map((d) => (
                <tr key={d.id} className="border-t border-sand-soft">
                  <td className={`${tdCls} font-mono text-xs`}>{d.doc_code}</td>
                  <td className={tdCls}>{RETURN_KIND_LABELS[d.return_kind] ?? d.return_kind}</td>
                  <td className={tdCls}>{lineLabelById.get(d.business_line_id) ?? "—"}</td>
                  <td className={tdCls}>{d.partner_id ? partnerName.get(d.partner_id) : d.supplier_id ? supplierName.get(d.supplier_id) : "—"}</td>
                  <td className={tdCls}>{formatDate(d.return_date)}</td>
                  <td className={tdCls}><StatusBadge status={d.status} /></td>
                  <td className={tdCls}>
                    {d.status === "DRAFT" && canReturn && (
                      <form action={confirmReturnAction}>
                        <input type="hidden" name="id" value={d.id} />
                        <SubmitButton className={btnGhostCls}>Xác nhận trả hàng</SubmitButton>
                      </form>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </TableWrap>
        )}
      </div>
      )}
    </>
  );
}
