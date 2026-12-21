import { BackLink, Card, EmptyState, NotConfigured, PageHeader, StatusBadge, TableWrap, btnCls, btnGhostCls, inputCls, labelCls, tdCls, thCls } from "@/components/ui";
import DateInput from "@/components/DateInput";
import DeleteAllocationButton from "@/components/DeleteAllocationButton";
import SubmitButton from "@/components/SubmitButton";
import { confirmAllocationAction, confirmAndIssueVatInvoiceAction, createAllocationDocumentsAction, deleteDraftAllocationAction } from "@/lib/actions";
import { getBusinessLineContext } from "@/lib/business-lines";
import { getAllocationDetail, getCurrentProfile, listPartners, listProducts } from "@/lib/queries";
import { formatNumber, formatVND } from "@/lib/format";
import { NATURE_LABELS, isReadOnlyRole } from "@/lib/types";

export const dynamic = "force-dynamic";

export default async function AllocationDetailPage({
  params,
  searchParams,
}: {
  params: { id: string };
  searchParams: { ok?: string; error?: string };
}) {
  const [detail, products, profile, partners] = await Promise.all([getAllocationDetail(params.id), listProducts(), getCurrentProfile(), listPartners()]);
  if (!detail.configured) return (<><PageHeader title="Chia hàng đã bán cho từng lô" /><NotConfigured /></>);
  if (!detail.slip) return (<><BackLink href="/partner-consumption" label="Quay lại" /><EmptyState message="Không tìm thấy phiếu phân bổ." /></>);
  const slip = detail.slip;
  // P2 (BL-001): phiếu ngành khác thì không mở được bằng đường dẫn trực tiếp.
  const ctx = await getBusinessLineContext();
  if (ctx.mode === "NONE" || (ctx.mode === "LINE" && slip.business_line_id !== ctx.lineId)) {
    return (<><BackLink href="/partner-consumption" label="Quay lại Tiêu thụ của đối tác" /><EmptyState message="Phiếu phân bổ này không thuộc ngành hàng bạn được làm việc." /></>);
  }
  const readOnly = isReadOnlyRole(profile.data?.role);
  const productName = new Map(products.data.map((p) => [p.id, `${p.sku} — ${p.name}`]));
  const partnerName = new Map(partners.data.map((p) => [p.id, p.name]));
  const documented = new Set(detail.documentedLineIds);
  const pendingCount = detail.lines.filter((l) => !documented.has(l.id)).length;
  const hasUninvoiced = detail.lines.some((l) => l.invoice_status !== "INVOICED");

  return (
    <>
      <BackLink href="/partner-consumption" label="Quay lại Tiêu thụ của đối tác" />
      <PageHeader
        title={`Chia hàng đã bán ${slip.doc_code}`}
        description="Mỗi dòng gán một lượng đã tiêu thụ vào đúng một lô và một tính chất nguồn. Chứng từ (BH/KG) được tạo từ các dòng này — không bao giờ nhập lại trên hoá đơn."
        action={<StatusBadge status={slip.status} />}
      />
      {searchParams.ok && <p className="mb-4 rounded-md bg-green-50 px-3 py-2 text-sm text-green-700">Đã lưu thành công.</p>}
      {searchParams.error && <p role="alert" className="mb-4 rounded-md bg-red-50 px-3 py-2 text-sm text-red-700">{searchParams.error}</p>}
      <Card title="Các dòng">
        {detail.lines.length === 0 ? <EmptyState message="Chưa có dòng nào." /> : (
          <TableWrap>
            <thead>
              <tr>
                <th className={thCls}>Sản phẩm</th>
                <th className={thCls}>Tính chất</th>
                <th className={`${thCls} text-right`}>Số lượng</th>
                <th className={`${thCls} text-right`}>Đơn giá</th>
                <th className={`${thCls} text-right`}>Thành tiền</th>
                <th className={thCls}>Chứng từ</th>
                <th className={thCls}>Trạng thái hoá đơn</th>
              </tr>
            </thead>
            <tbody>
              {detail.lines.map((l) => (
                <tr key={l.id} className="border-t border-sand-soft hover:bg-sand/60 transition-colors">
                  <td className={tdCls}>{productName.get(l.product_id) ?? l.product_id}</td>
                  <td className={tdCls}>{NATURE_LABELS[l.nature] ?? l.nature}</td>
                  <td className={`${tdCls} text-right font-mono`}>{formatNumber(l.qty)}</td>
                  <td className={`${tdCls} text-right font-mono`}>{formatVND(l.unit_price)}</td>
                  <td className={`${tdCls} text-right font-mono font-medium text-sand-ink`}>{formatVND(Number(l.qty) * Number(l.unit_price))}</td>
                  <td className={tdCls}>{documented.has(l.id) ? "Đã tạo" : "Chờ tạo"}</td>
                  <td className={tdCls}><StatusBadge status={l.invoice_status} /></td>
                </tr>
              ))}
            </tbody>
          </TableWrap>
        )}
        <div className="mt-4 space-y-4">
          {!readOnly && hasUninvoiced && (
            <form action={confirmAndIssueVatInvoiceAction} className="space-y-3 rounded-md border border-sand-border px-3 py-3">
              <p className="text-sm font-medium text-sand-ink">Xác nhận &amp; Xuất Hoá đơn GTGT (1-Click)</p>
              <p className="text-xs text-sand-muted">
                Nhập đủ thông tin hoá đơn trước khi bấm — hệ thống không tự sinh số hoá đơn, ký hiệu hay ngày nữa.
                Đối tác giữ kho trên hoá đơn là {partnerName.get(slip.partner_id) ?? "—"}; người mua ghi ở ô riêng bên dưới.
              </p>
              <input type="hidden" name="id" value={slip.id} />
              <div className="grid gap-3 md:grid-cols-3">
                <div><label className={labelCls}>Số hoá đơn *</label><input name="invoice_no" required className={inputCls} /></div>
                <div><label className={labelCls}>Ký hiệu *</label><input name="symbol" required className={inputCls} placeholder="1C26TVK" /></div>
                <div><label className={labelCls}>Ngày hoá đơn *</label><DateInput name="invoice_date" required className={inputCls} /></div>
                <div><label className={labelCls}>Người mua (xuất hoá đơn cho) *</label>
                  <select name="buyer_partner_id" required className={inputCls}><option value="">— Chọn —</option>{partners.data.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></div>
                <div><label className={labelCls}>Nhà cung cấp hoá đơn điện tử</label><input name="provider" className={inputCls} placeholder="MISA / Viettel…" /></div>
              </div>
              <SubmitButton className="inline-flex items-center gap-1.5 rounded-lg bg-emerald-600 px-4 py-2 text-sm font-semibold text-white shadow-sm hover:bg-emerald-500 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-emerald-600">
                ⚡ Xác nhận &amp; Xuất Hoá đơn GTGT (1-Click)
              </SubmitButton>
            </form>
          )}
          <div className="flex flex-wrap items-center gap-3">
          {!readOnly && slip.status === "DRAFT" && (
            <form action={confirmAllocationAction}>
              <input type="hidden" name="id" value={slip.id} />
              <SubmitButton className={btnCls}>Xác nhận chia hàng (kiểm tra 3 điều)</SubmitButton>
            </form>
          )}
          {!readOnly && slip.status === "DRAFT" && (
            <DeleteAllocationButton allocationId={slip.id} docCode={slip.doc_code} action={deleteDraftAllocationAction} />
          )}
          {!readOnly && slip.status === "CONFIRMED" && pendingCount > 0 && (
            <form action={createAllocationDocumentsAction}>
              <input type="hidden" name="id" value={slip.id} />
              <SubmitButton className={btnCls}>
                Tạo chứng từ BH/KG cho {pendingCount} dòng đang chờ
              </SubmitButton>
            </form>
          )}
          {slip.status === "CONFIRMED" && !hasUninvoiced && (
            <p className="text-sm text-emerald-600 font-medium">Mọi dòng đều đã có chứng từ BH/KG và đã xuất Hoá đơn GTGT.</p>
          )}
          <a href="/invoices" className={btnGhostCls}>Đi tới Hoá đơn GTGT (theo dõi nội bộ)</a>
          </div>
        </div>
      </Card>
    </>
  );
}
