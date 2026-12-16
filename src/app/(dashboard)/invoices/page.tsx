import { Card, EmptyState, NotConfigured, PageHeader, StatusBadge, TableWrap, btnCls, btnGhostCls, inputCls, labelCls, tdCls, thCls } from "@/components/ui";
import DateInput from "@/components/DateInput";
import SubmitButton from "@/components/SubmitButton";
import NoBusinessLineNotice from "@/components/NoBusinessLineNotice";
import { cancelVatInvoiceAction, createVatInvoiceAction } from "@/lib/actions";
import ExportExcelButton from "@/components/ExportExcelButton";
import { getBusinessLineContext } from "@/lib/business-lines";
import { getCurrentProfile, getVatInvoiceMode, listPartners, listUninvoicedLines, listVatInvoices } from "@/lib/queries";
import { formatDate, formatNumber, formatVND } from "@/lib/format";
import { BUSINESS_LINE_LABELS, STATUS_LABELS } from "@/lib/types";
import type { AnyRow, BusinessLineCode } from "@/lib/types";
import { groupUninvoicedLinesByLine } from "@/lib/vat";

export const dynamic = "force-dynamic";

export default async function InvoicesPage({
  searchParams,
}: {
  searchParams: { ok?: string; error?: string; cancelled?: string };
}) {
  // P4b: hoá đơn GTGT tách theo ngành — mỗi hoá đơn chỉ ghi cho một ngành.
  const ctx = await getBusinessLineContext();
  const lineFilter = ctx.mode === "LINE" ? ctx.lineId : ctx.mode === "NONE" ? null : undefined;
  const [invoices, uninvoiced, partners, profile, vatMode] = await Promise.all([
    listVatInvoices(lineFilter),
    listUninvoicedLines(lineFilter),
    listPartners(),
    getCurrentProfile(),
    getVatInvoiceMode(),
  ]);
  const defaultCombine = vatMode !== "SEPARATE";
  const configured = invoices.configured;
  const canRecord = profile.data?.role === "OWNER" || profile.data?.role === "ACCOUNTING";
  const partnerName = new Map(partners.data.map((p) => [p.id, p.name]));
  const lineLabelById = new Map(ctx.lines.map((l) => [l.id, BUSINESS_LINE_LABELS[l.code as BusinessLineCode] ?? l.code]));
  const lineLabel = (lineId: string | null | undefined) =>
    lineId ? (lineLabelById.get(lineId) ?? "Ngành khác") : "Chưa phân loại";
  const invoiceRows = invoices.data.map((inv) => ({
    "Số hoá đơn": inv.invoice_no,
    "Ký hiệu": inv.symbol,
    "Đối tác giữ kho": inv.partner_id ? partnerName.get(inv.partner_id) ?? "—" : "—",
    "Người mua": inv.buyer_partner_id ? partnerName.get(inv.buyer_partner_id) ?? "—" : "—",
    "Ngày": formatDate(inv.invoice_date),
    "Ngành": lineLabel(inv.business_line_id),
    "Trước thuế": Number(inv.total_before_tax) || 0,
    "VAT": Number(inv.total_vat) || 0,
    "Tổng": Number(inv.total_amount) || 0,
    "Trạng thái": STATUS_LABELS[inv.status] ?? inv.status,
    "Ngày hủy": inv.cancelled_at ? formatDate(inv.cancelled_at) : "",
  }));
  const partnerOptions = partners.data.map((p) => ({ value: p.id, label: p.name }));
  // Các dòng chưa ghi hoá đơn chia thẻ theo ngành (dòng thuộc sản phẩm
  // chưa phân loại gom riêng — phải phân loại trước khi ghi).
  type UninvoicedRow = AnyRow & { id: string; business_line_id: string | null };
  const lineGroups = groupUninvoicedLinesByLine<UninvoicedRow>(
    uninvoiced.data.map(
      (l) =>
        ({
          ...l,
          business_line_id: (l.products?.business_line_id as string | null) ?? null,
        }) as UninvoicedRow,
    ),
  );

  return (
    <>
      <PageHeader
        title="Hoá đơn GTGT (theo dõi nội bộ)"
        description="Ghi nhận hóa đơn GTGT đã xuất cho hàng trên phiếu bán. Số còn được xuất bằng số đã bán trừ hàng đã trả và số đã xuất hóa đơn. Mỗi hóa đơn thuộc một ngành hàng."
      />
      {!configured && <NotConfigured />}
      {ctx.mode === "NONE" && <NoBusinessLineNotice />}
      {ctx.mode === "NONE" ? null : (
      <>
      {searchParams.ok && <p className="mb-4 rounded-md bg-green-50 px-3 py-2 text-sm text-green-700">Đã ghi nhận hoá đơn.</p>}
      {searchParams.cancelled && <p className="mb-4 rounded-md bg-green-50 px-3 py-2 text-sm text-green-700">Đã hủy ghi nhận. Có thể xác nhận trả hàng, rồi ghi nhận hóa đơn mới cho số lượng còn lại.</p>}
      {searchParams.error && <p role="alert" className="mb-4 rounded-md bg-rose-50 px-3 py-2 text-sm text-rose-800">{searchParams.error}</p>}
      <p className="mb-4 text-xs text-sand-muted">Hóa đơn chưa phân loại chỉ hiện ở chế độ Toàn công ty.</p>
      <div className="space-y-6">
        {canRecord && (
        <>
        {uninvoiced.data.length === 0 ? (
          <Card title="Ghi nhận hoá đơn GTGT từ dòng chứng từ">
            <EmptyState message="Chưa có dòng phiếu chưa xuất hoá đơn. Hãy xác nhận phiếu bán hàng hoặc phiếu chia hàng trước." />
          </Card>
        ) : (
          lineGroups.map((g) => (
            <Card key={g.lineId ?? "unclassified"} title={`Ghi nhận hoá đơn GTGT — ${lineLabel(g.lineId)}`}>
              {g.lineId === null ? (
                <div className="space-y-2">
                  <p className="rounded-md bg-amber-50 px-3 py-2 text-sm text-amber-800">
                    Các dòng dưới đây thuộc sản phẩm chưa phân loại ngành — phân loại sản phẩm trước khi ghi hoá đơn (một hoá đơn GTGT chỉ ghi cho một ngành).
                  </p>
                  {g.lines.map((l) => (
                    <div key={l.id} className="flex items-center gap-3 rounded-md border border-sand-border px-3 py-2 text-sm">
                      <span className="font-mono text-xs">{l.document?.doc_code}</span>
                      <span className="rounded bg-sand-soft px-1.5 py-0.5 text-xs">{l.document?.doc_kind}</span>
                      <span className="rounded bg-sand-soft px-1.5 py-0.5 text-xs">{partnerName.get(l.document?.partner_id) ?? "—"}</span>
                      <span>{l.products?.sku} — {l.products?.name}</span>
                      <span className="ml-auto">Còn được xuất <strong>{formatNumber(l.qty_invoiceable)}</strong></span>
                    </div>
                  ))}
                </div>
              ) : (
                <form action={createVatInvoiceAction} className="space-y-4">
                  {(() => {
                    // (0033) Đối tác giữ kho phải khớp chứng từ của các
                    // dòng đã chọn — tự điền và khoá khi cả nhóm dòng
                    // chỉ thuộc một đối tác giữ kho; nhiều đối tác thì
                    // để người dùng chọn, RPC sẽ chặn nếu lệch dòng.
                    const docPartnerIds = Array.from(
                      new Set(g.lines.map((l) => l.document?.partner_id).filter(Boolean)),
                    );
                    const lockedPartner = docPartnerIds.length === 1 ? docPartnerIds[0] as string : null;
                    return (
                  <div className="grid gap-3 md:grid-cols-3">
                    <div><label className={labelCls}>Đối tác giữ kho (phải khớp chứng từ)</label>
                      {lockedPartner ? (
                        <>
                          <select className={inputCls} value={lockedPartner} disabled><option value={lockedPartner}>{partnerName.get(lockedPartner) ?? lockedPartner}</option></select>
                          <input type="hidden" name="partner_id" value={lockedPartner} />
                        </>
                      ) : (
                        <select name="partner_id" className={inputCls}><option value="">— Chọn —</option>{partnerOptions.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}</select>
                      )}
                      <p className="mt-1 text-xs text-sand-muted">Đối tác giữ kho trên phiếu bán (vd Apeiron) — không phải người mua.</p></div>
                    <div><label className={labelCls}>Người mua (xuất hoá đơn cho) *</label>
                      <select name="buyer_partner_id" required className={inputCls}><option value="">— Chọn —</option>{partnerOptions.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}</select>
                      <p className="mt-1 text-xs text-sand-muted">Khách hàng thật trên hoá đơn (vd Bia Sài Gòn, Âu Châu).</p></div>
                    <div><label className={labelCls}>Ngày hoá đơn *</label><DateInput name="invoice_date" required className={inputCls} /></div>
                    <div><label className={labelCls}>Số hoá đơn *</label><input name="invoice_no" required className={inputCls} /></div>
                    <div><label className={labelCls}>Ký hiệu *</label><input name="symbol" required className={inputCls} placeholder="1C25T…" /></div>
                    <div><label className={labelCls}>Nhà cung cấp hoá đơn điện tử</label><input name="provider" className={inputCls} placeholder="MISA / Viettel…" /></div>
                  </div>
                    );
                  })()}
                  <label className="flex cursor-pointer items-start gap-3 rounded-md border border-sand-border px-3 py-2 text-sm hover:bg-sand">
                    <input type="checkbox" name="combine" value="1" defaultChecked={defaultCombine} className="mt-0.5 h-4 w-4" />
                    <span>
                      <strong>Gộp thành 1 hoá đơn GTGT</strong> cho cả phần bán thẳng (BH) và phần ký gửi (KG).
                      Bỏ chọn = <strong>tách thành 2 hoá đơn</strong>: hoá đơn BH dùng Số hoá đơn / Ký hiệu ở trên,
                      hoá đơn KG dùng hai ô phần ký gửi bên dưới.
                      <span className="block text-xs text-sand-muted">Ô này đang đặt theo mặc định ở Cài đặt ({defaultCombine ? "Gộp" : "Tách"}) — đổi tại đây chỉ áp dụng cho lần xuất này.</span>
                    </span>
                  </label>
                  <div className="grid gap-3 md:grid-cols-2">
                    <div><label className={labelCls}>Số hoá đơn phần ký gửi (chỉ khi tách)</label><input name="invoice_no_kg" className={inputCls} /></div>
                    <div><label className={labelCls}>Ký hiệu phần ký gửi (chỉ khi tách)</label><input name="symbol_kg" className={inputCls} placeholder="1C25T…" /></div>
                  </div>
                  <div className="space-y-2">
                    <p className={labelCls}>Chọn dòng và nhập số lượng ghi trên hóa đơn</p>
                    {g.lines.map((l) => (
                      <div key={l.id} className="flex flex-wrap items-center justify-between gap-3 rounded-md border border-sand-border px-3 py-2 text-sm">
                        <label className="flex cursor-pointer items-center gap-3">
                          <input type="checkbox" name="line_id" value={l.id} className="h-4 w-4" />
                          <span>
                            {l.document?.doc_code} · {l.products?.sku} — {l.products?.name}
                            <span className="block text-xs text-sand-muted">
                              Đã bán {formatNumber(l.qty_sold)} · Đã trả {formatNumber(l.qty_returned)} · Đã xuất {formatNumber(l.qty_invoiced)}
                              {" · "}<strong>Còn được xuất {formatNumber(l.qty_invoiceable)}</strong>
                            </span>
                          </span>
                        </label>
                        <label className="flex items-center gap-2 text-xs">
                          Số lượng xuất
                          <input name={`qty_${l.id}`} type="number" min={1} max={Number(l.qty_invoiceable)} step={1}
                            defaultValue={Number(l.qty_invoiceable)} className={`${inputCls} w-24`} />
                        </label>
                      </div>
                    ))}
                  </div>
                  <SubmitButton className={btnCls}>Ghi nhận hoá đơn</SubmitButton>
                </form>
              )}
            </Card>
          ))
        )}
        </>
        )}

        <div className="mb-3 flex items-center justify-between">
          <h2 className="text-sm font-semibold text-sand-ink">Hoá đơn đã xuất</h2>
          {invoices.data.length > 0 && <ExportExcelButton filename="hoa-don-gtgt.xlsx" rows={invoiceRows} />}
        </div>
        {invoices.data.length === 0 ? <EmptyState message="Chưa có hoá đơn GTGT." /> : (
          <TableWrap>
            <thead><tr><th className={thCls}>Số hoá đơn</th><th className={thCls}>Ký hiệu</th><th className={thCls}>Đối tác giữ kho</th><th className={thCls}>Người mua</th><th className={thCls}>Ngày</th><th className={thCls}>Ngành</th><th className={`${thCls} text-right`}>Trước thuế</th><th className={`${thCls} text-right`}>VAT</th><th className={`${thCls} text-right`}>Tổng</th><th className={thCls}>Trạng thái</th><th className={thCls}></th></tr></thead>
            <tbody>
              {invoices.data.map((inv) => (
                <tr key={inv.id} className="border-t border-sand-soft hover:bg-sand/60 transition-colors">
                  <td className={`${tdCls} font-mono text-xs font-semibold text-sand-ink`}>{inv.invoice_no}</td>
                  <td className={tdCls}>{inv.symbol}</td>
                  <td className={tdCls}>{inv.partner_id ? partnerName.get(inv.partner_id) ?? "—" : "—"}</td>
                  <td className={tdCls}>{inv.buyer_partner_id ? partnerName.get(inv.buyer_partner_id) ?? "—" : "—"}</td>
                  <td className={tdCls}>{formatDate(inv.invoice_date)}</td>
                  <td className={tdCls}>{lineLabel(inv.business_line_id)}</td>
                  <td className={`${tdCls} text-right font-mono text-sand-ink`}>{formatVND(inv.total_before_tax)}</td>
                  <td className={`${tdCls} text-right font-mono text-sand-ink`}>{formatVND(inv.total_vat)}</td>
                  <td className={`${tdCls} text-right font-mono font-medium text-sand-ink`}>{formatVND(inv.total_amount)}</td>
                  <td className={tdCls}><StatusBadge status={inv.status} />{inv.cancelled_at && <div className="mt-1 text-xs text-sand-muted">Hủy ngày {formatDate(inv.cancelled_at)}</div>}</td>
                  <td className={tdCls}>
                    {inv.status === "ISSUED" && canRecord && (
                      <form action={cancelVatInvoiceAction}>
                        <input type="hidden" name="id" value={inv.id} />
                        <SubmitButton className={btnGhostCls}>Huỷ ghi nhận</SubmitButton>
                      </form>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </TableWrap>
        )}
        <p className="text-xs text-sand-muted">Hủy ghi nhận sẽ mở lại số lượng của hóa đơn đó. Hóa đơn đã hủy vẫn nằm trong lịch sử và giữ số, ký hiệu cũ.</p>
      </div>
      </>
      )}
    </>
  );
}
