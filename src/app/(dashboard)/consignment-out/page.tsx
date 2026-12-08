import { Card, EmptyState, NotConfigured, PageHeader, StatusBadge, TableWrap, btnCls, inputCls, labelCls, tdCls, thCls } from "@/components/ui";
import DateInput from "@/components/DateInput";
import SubmitButton from "@/components/SubmitButton";
import ItemsRows from "@/components/ItemsRows";
import ImportConsignmentOut from "@/components/ImportConsignmentOut";
import NoBusinessLineNotice from "@/components/NoBusinessLineNotice";
import { confirmConsignmentOutAction, createConsignmentOutAction, importConsignmentOutAction } from "@/lib/actions";
import { getBusinessLineContext } from "@/lib/business-lines";
import { buildProductCodeMap, getCurrentProfile, listBatchesForSales, listConsignmentOutSlips, listPartners, listProductCodes, listProductFitments, listProducts, listSuppliers } from "@/lib/queries";
import { formatDate } from "@/lib/format";
import { compareLotOrder, isOilLineCode } from "@/lib/product-match";
import { BUSINESS_LINE_LABELS, OWNERSHIP_LABELS, isReadOnlyRole, type AnyRow, type PosProduct } from "@/lib/types";

export const dynamic = "force-dynamic";

export default async function ConsignmentOutPage({
  searchParams,
}: {
  searchParams: { ok?: string };
}) {
  // P2: phiếu + sản phẩm lọc theo ngành đang làm việc.
  const ctx = await getBusinessLineContext();
  const lineFilter = ctx.mode === "LINE" ? ctx.lineId : ctx.mode === "NONE" ? null : undefined;
  const [slips, partners, batchStock, suppliers, products, productCodes, fitments, profile] = await Promise.all([
    listConsignmentOutSlips(lineFilter),
    listPartners(),
    listBatchesForSales(),
    listSuppliers(),
    listProducts(lineFilter),
    listProductCodes(),
    listProductFitments(),
    getCurrentProfile(),
  ]);
  const lineLabelById = new Map(ctx.lines.map((l) => [l.id, BUSINESS_LINE_LABELS[l.code]]));
  const configured = slips.configured;
  const readOnly = isReadOnlyRole(profile.data?.role);
  const partnerName = new Map(partners.data.map((p) => [p.id, p.name]));
  const draftSlips = slips.data.filter((s) => s.status === "DRAFT");
  const confirmedSlips = slips.data.filter((s) => s.status !== "DRAFT");
  const partnerOptions = partners.data.map((p) => ({ value: p.id, label: p.name }));
  const ownBatches = Array.from(
    new Map(
      batchStock.data
        .filter((r) => r.location_kind === "OWN_WAREHOUSE")
        .map((r) => [r.batch_id, r])
    ).values()
  );
  const batchOptions = ownBatches.map((r) => ({
    value: r.batch_id,
    label: `${r.batch_code} — ${r.product_name} (${OWNERSHIP_LABELS[r.ownership] ?? r.ownership}${r.supplier_name ? " / " + r.supplier_name : ""})`,
  }));
  // Danh mục cho import Excel (giống form bán hàng): khớp tên + dòng xe,
  // tra mã, rồi phân bổ theo thứ tự xuất kho (FIFO; nhớt FEFO theo hạn
  // dùng). Hàng đợi: mỗi lô mang tồn tại vị trí kho mình giữ nhiều nhất
  // (đúng vị trí phiếu sẽ trừ — cùng logic mainOwnLocations phía server).
  // Lô ký gửi của nhà cung cấp chưa cho ký gửi tiếp (ô D khoá) thì loại
  // khỏi hàng đợi.
  const fitmentsByProduct = new Map<string, string[]>();
  for (const f of fitments.data) {
    const v = f.vehicles as AnyRow | AnyRow[] | null;
    const model = Array.isArray(v) ? v[0]?.model : v?.model;
    if (!model) continue;
    const list = fitmentsByProduct.get(f.product_id) ?? [];
    if (!list.includes(String(model))) list.push(String(model));
    fitmentsByProduct.set(f.product_id, list);
  }
  const posProducts: PosProduct[] = products.data.map((p) => ({
    id: p.id,
    name: p.name,
    sku: p.sku,
    retailPrice: Number(p.retail_price) || 0,
    garagePrice: Number(p.garage_price) || 0,
    wholesalePrice: Number(p.wholesale_price) || 0,
    fitments: fitmentsByProduct.get(p.id) ?? [],
  }));
  const productById = new Map(products.data.map((p) => [p.id, p]));
  const codeMapRaw = buildProductCodeMap(products.data, productCodes.data);
  const gkCodeMap: Record<string, { productId: string; productName: string }> = {};
  for (const [code, productId] of Object.entries(codeMapRaw)) {
    const p = productById.get(productId);
    if (p) gkCodeMap[code] = { productId, productName: p.name };
  }
  const subOkBySupplier = new Map(
    suppliers.data.map((s) => [s.id, !!s.allow_sub_consignment])
  );
  const mainOwnQtyByBatch = new Map<string, number>();
  for (const r of batchStock.data) {
    if (r.location_kind !== "OWN_WAREHOUSE") continue;
    const prev = mainOwnQtyByBatch.get(r.batch_id) ?? 0;
    if (Number(r.qty) > prev) mainOwnQtyByBatch.set(r.batch_id, Number(r.qty));
  }
  const gkFifoBatches: Record<string, { batch_id: string; batch_code: string; ownership: string; mainOwnQty: number }[]> = {};
  // P2: FEFO theo ngành chuẩn business_line_code của lô (không theo tên
  // nhóm hàng).
  for (const r of [...ownBatches].sort((a, b) =>
    compareLotOrder(a, b, isOilLineCode((a as AnyRow).business_line_code))
  )) {
    const q = mainOwnQtyByBatch.get(r.batch_id) ?? 0;
    if (q <= 0) continue;
    if (r.ownership === "CONSIGNED" && !subOkBySupplier.get(r.supplier_id)) continue;
    (gkFifoBatches[r.product_id] ??= []).push({
      batch_id: r.batch_id,
      batch_code: r.batch_code,
      ownership: OWNERSHIP_LABELS[r.ownership] ?? r.ownership,
      mainOwnQty: q,
    });
  }

  return (
    <>
      <PageHeader
        title="Gửi ký gửi (GK)"
        description="Gửi hàng cho đối tác chỉ thay đổi nơi giữ hàng — hàng vẫn là của TVK, chưa ghi doanh thu và chưa ghi phải thu cho tới khi đối tác báo đã bán. Gửi tiếp hàng ký gửi của nhà cung cấp cho đối tác khác bị chặn, trừ khi nhà cung cấp đó cho phép."
      />
      {!configured && <NotConfigured />}
      {ctx.mode === "NONE" && <NoBusinessLineNotice />}
      {ctx.mode !== "NONE" && searchParams.ok && <p className="mb-4 rounded-md bg-green-50 px-3 py-2 text-sm text-green-700">Đã lưu thành công.</p>}
      {ctx.mode === "NONE" ? null : (
      <div className="space-y-6">
        <GkDraftsCard rows={draftSlips} partnerName={partnerName} readOnly={readOnly} />
        {!readOnly && (
        <>
        <Card title="Phiếu gửi ký gửi / giao hàng mới">
          <form action={createConsignmentOutAction} className="space-y-4">
            <div className="grid gap-3 md:grid-cols-4">
              <div><label className={labelCls}>Đối tác *</label>
                <select name="partner_id" required className={inputCls}><option value="">— Chọn —</option>{partnerOptions.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}</select></div>
              <div><label className={labelCls}>Ngày phiếu</label><DateInput name="slip_date" className={inputCls} /></div>
              <div><label className={labelCls}>Hạn trả hàng</label><DateInput name="settlement_due_date" className={inputCls} /></div>
              <div><label className={labelCls}>Hạn trả</label><DateInput name="return_by_date" className={inputCls} /></div>
            </div>
            {/* P2: phiếu GK thuộc ngành đang làm việc; ALL thì chọn rõ. */}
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
            <ItemsRows fields={[
              { name: "batch_id", label: "Lô (tại Kho TVK)", type: "select", options: batchOptions },
              { name: "qty", label: "Số lượng", type: "number" },
              {
                name: "term",
                label: "Điều khoản",
                type: "select",
                options: [
                  { value: "CONSIGNMENT", label: "Ký gửi" },
                  { value: "PURCHASE", label: "Mua đứt" },
                ],
              },
              { name: "transfer_price", label: "Giá chuyển giao / giá thoả thuận (₫)", type: "number", step: "1000" },
            ]} initialRows={2} />
            <p className="text-xs text-sand-muted">Kho nguồn được tự động xác định từ vị trí hiện tại của lô. Giá chuyển giao dùng để kiểm tra hạn mức ký gửi của đối tác khi xác nhận. Muốn bán đứt thì dùng mục Bán hàng — phiếu này chỉ gửi ký gửi.</p>
            <SubmitButton className={btnCls}>Tạo phiếu nháp</SubmitButton>
          </form>
        </Card>
        <Card title="Nhập từ Excel (GK)">
          <ImportConsignmentOut partners={partners.data} products={posProducts} codeMap={gkCodeMap} fifoBatches={gkFifoBatches} action={importConsignmentOutAction} lineContext={ctx} />
        </Card>
        </>
        )}

        {confirmedSlips.length === 0 ? (
          draftSlips.length === 0 && <EmptyState message="Chưa có phiếu gửi." />
        ) : (
          <TableWrap>
            <thead><tr><th className={thCls}>Mã</th><th className={thCls}>Đối tác</th><th className={thCls}>Ngành</th><th className={thCls}>Ngày</th><th className={thCls}>Hạn trả hàng</th><th className={thCls}>Trạng thái</th></tr></thead>
            <tbody>
              {confirmedSlips.map((s) => (
                <tr key={s.id} className="border-t border-sand-soft">
                  <td className={`${tdCls} font-mono text-xs`}>{s.doc_code}</td>
                  <td className={tdCls}>{partnerName.get(s.partner_id) ?? "—"}</td>
                  <td className={tdCls}>{lineLabelById.get(s.business_line_id) ?? "—"}</td>
                  <td className={tdCls}>{formatDate(s.slip_date)}</td>
                  <td className={tdCls}>{formatDate(s.settlement_due_date)}</td>
                  <td className={tdCls}><StatusBadge status={s.status} /></td>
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

/** Phiếu gửi nháp chờ xác nhận — đặt lên đầu trang và tô nổi để dễ thấy: hàng chưa chuyển đi cho tới khi xác nhận. */
function GkDraftsCard({
  rows,
  partnerName,
  readOnly,
}: {
  rows: AnyRow[];
  partnerName: Map<string, string>;
  readOnly?: boolean;
}) {
  if (rows.length === 0) return null;
  return (
    <div className="rounded-xl border-2 border-amber-400 bg-amber-50 px-4 py-3 shadow-md">
      <p className="text-base font-bold text-amber-900">
        Phiếu gửi nháp chờ xác nhận ({rows.length})
      </p>
      <p className="mt-1 text-sm leading-relaxed text-amber-800">
        Hàng chưa chuyển đi. Bấm Xác nhận để chuyển hàng tới kho đối tác và ghi lại vào lịch sử kho.
      </p>
      <div className="mt-3 space-y-2">
        {rows.map((r) => (
          <div key={r.id} className="flex flex-wrap items-center gap-x-4 gap-y-2 rounded-lg border border-amber-300 bg-sand-card px-3 py-2 shadow-sm">
            <span className="font-mono text-sm font-bold text-sand-ink">{r.doc_code}</span>
            <span className="text-sm font-medium text-sand-ink">{partnerName.get(r.partner_id) ?? "—"}</span>
            <span className="text-sm text-sand-muted">{formatDate(r.slip_date)}</span>
            <span className="ml-auto">
              {!readOnly && (
                <form action={confirmConsignmentOutAction}>
                  <input type="hidden" name="id" value={r.id} />
                  <SubmitButton className={btnCls}>Xác nhận → chuyển hàng tới đối tác</SubmitButton>
                </form>
              )}
            </span>
          </div>
        ))}
      </div>
    </div>
  );
}
