import { Card, EmptyState, NotConfigured, PageHeader, StatusBadge, TableWrap, btnCls, inputCls, labelCls, tdCls, thCls } from "@/components/ui";
import DebtTerms from "@/components/DebtTerms";
import DateInput from "@/components/DateInput";
import SubmitButton from "@/components/SubmitButton";
import AgingTable from "@/components/AgingTable";
import NoBusinessLineNotice from "@/components/NoBusinessLineNotice";
import PaymentHistory from "@/components/PaymentHistory";
import { buildAging } from "@/lib/aging";
import { createSettlementAction, recordPayablePaymentAction } from "@/lib/actions";
import { getBusinessLineContext } from "@/lib/business-lines";
import { listPaymentsWithAllocations } from "@/lib/payment-allocations";
import { getCurrentProfile, getDebtByLine, listCashFunds, listPayables, listPurchaseReceipts, listSalesDocuments, listServicePurchases, listSettlements, listSuppliers } from "@/lib/queries";
import { formatDate, formatNumber, formatVND } from "@/lib/format";
import { BUSINESS_LINE_LABELS, isReadOnlyRole } from "@/lib/types";
import type { BusinessLineCode } from "@/lib/types";

export const dynamic = "force-dynamic";

export default async function PayablesPage({
  searchParams,
}: {
  searchParams: { ok?: string; error?: string };
}) {
  const ctx = await getBusinessLineContext();
  const lineFilter = ctx.mode === "LINE" ? ctx.lineId : ctx.mode === "NONE" ? null : undefined;
  const [payables, settlements, suppliers, salesDocs, purchaseReceipts, servicePurchases, funds, profile, payments, settlementPayments, debtTotals] = await Promise.all([
    listPayables(lineFilter),
    listSettlements(),
    listSuppliers(),
    listSalesDocuments(lineFilter),
    listPurchaseReceipts(lineFilter),
    listServicePurchases(lineFilter),
    listCashFunds(),
    getCurrentProfile(),
    listPaymentsWithAllocations("OUT", lineFilter),
    // Không lọc ngành: dư nợ đợt chốt sổ tính theo phiếu toàn công ty.
    listPaymentsWithAllocations("OUT"),
    getDebtByLine(lineFilter),
  ]);
  const configured = payables.configured;
  const canEditTerms = ["OWNER", "ACCOUNTING"].includes(profile.data?.role ?? "");
  const readOnly = isReadOnlyRole(profile.data?.role);
  const supplierName = new Map(suppliers.data.map((s) => [s.id, s.name]));
  const activeFunds = funds.data.filter((f) => f.is_active);
  const hasBankFund = activeFunds.some((f) => f.kind === "BANK");
  // Mã chứng từ gốc của từng khoản phải trả: khoản mua hàng -> phiếu nhập
  // (PN-...), khoản mua dịch vụ -> phiếu dịch vụ (DV-...), khoản ký gửi
  // đã bán -> chứng từ bán (BH/KG-...).
  const salesDocCode = new Map(salesDocs.data.map((d) => [d.id, d.doc_code]));
  const purchaseReceiptCode = new Map(purchaseReceipts.data.map((r) => [r.id, r.doc_code]));
  const servicePurchaseCode = new Map(servicePurchases.data.map((r) => [r.id, r.doc_code]));
  const sourceLabel = (p: (typeof payables.data)[number]) =>
    p.source_kind === "PURCHASE"
      ? (purchaseReceiptCode.get(p.purchase_receipt_id) ?? "Phiếu nhập")
      : p.source_kind === "SERVICE"
        ? (servicePurchaseCode.get(p.service_purchase_id) ?? "Mua dịch vụ")
        : (salesDocCode.get(p.source_document_id) ?? "—");
  const open = payables.data.filter((p) => p.status === "UNPAID" || p.status === "PARTIAL");
  const totals = debtTotals.filter((row) => row.kind === "PAYABLE");
  const totalOutstanding = totals.reduce((sum, row) => sum + row.outstanding, 0);
  // P4b: dư nợ còn phải trả tách theo ngành (khoản chưa phân loại gom riêng).
  const lineLabelById = new Map(ctx.lines.map((l) => [l.id, BUSINESS_LINE_LABELS[l.code as BusinessLineCode] ?? l.code]));
  const lineLabel = (lineId: string | null | undefined) =>
    lineId ? (lineLabelById.get(lineId) ?? "Ngành khác") : "Chưa phân loại";
  const outstandingByLine = new Map(totals.map((row) => [row.lineId, row.outstanding]));
  const supplierSettlements = settlements.data.filter((s) => s.party_kind === "SUPPLIER");

  return (
    <>
      <PageHeader title="Phải trả nhà cung cấp" description="Khoản phải trả được tạo tự động theo 3 cách: khi một lô ký gửi bán được (theo đúng giá ký gửi đã thoả thuận của lô đó), khi xác nhận phiếu nhập mua hàng (bằng tổng tiền phiếu, hạn trả theo số ngày trả của nhà cung cấp đó), và khi xác nhận phiếu mua dịch vụ (bằng tổng tiền phiếu đã gồm VAT và đã trừ giảm trừ, hạn trả theo số ngày trả của nhà cung cấp đó). Giảm giá cho khách hàng không bao giờ thay đổi các số tiền này." />
      {!configured && <NotConfigured />}
      {ctx.mode === "NONE" && <NoBusinessLineNotice />}
      {ctx.mode === "NONE" ? null : (
      <>
      {searchParams.ok && <p className="mb-4 rounded-md bg-green-50 px-3 py-2 text-sm text-green-700">Đã lưu thành công.</p>}
      {searchParams.error === "overpayment" && (
        <p role="alert" className="mb-4 rounded-md bg-red-50 px-3 py-2 text-sm text-red-700">
          Số tiền thanh toán vượt quá công nợ còn lại của khoản phải trả.
        </p>
      )}
      <p className="mb-4 text-sm text-sand-muted">Tổng còn nợ: <strong>{formatVND(totalOutstanding)}</strong></p>
      <p className="mb-4 text-xs text-sand-muted">Công nợ chưa phân loại chỉ hiện ở chế độ Toàn công ty.</p>
      {outstandingByLine.size > 1 && (
        <p className="mb-4 text-sm text-sand-muted">
          Theo ngành:{" "}
          {Array.from(outstandingByLine.entries()).map(([lineId, amount], i) => (
            <span key={lineId ?? "unclassified"}>
              {i > 0 ? " • " : ""}{lineLabel(lineId)} <strong>{formatVND(amount)}</strong>
            </span>
          ))}
        </p>
      )}

      {open.length > 0 && (
        <div className="mb-4">
          <AgingTable
            title="Tuổi nợ phải trả"
            partyLabel="Nhà cung cấp"
            rows={buildAging(
              open.map((p) => ({ partyId: p.supplier_id, due_date: p.due_date, amount: p.amount, amount_paid: p.amount_paid })),
              supplierName,
            )}
          />
        </div>
      )}

      {payables.data.length === 0 ? <EmptyState message="Chưa có khoản phải trả. Xác nhận một phiếu nhập mua hàng, một phiếu mua dịch vụ, hoặc bán một lô ký gửi để tạo khoản phải trả." /> : (
        <TableWrap>
          <thead><tr><th className={thCls}>Nhà cung cấp</th><th className={thCls}>Chứng từ</th><th className={thCls}>Ngành</th><th className={`${thCls} text-right`}>Số lượng</th><th className={`${thCls} text-right`}>Giá ký gửi</th><th className={`${thCls} text-right`}>Số tiền</th><th className={`${thCls} text-right`}>Đã trả</th><th className={`${thCls} text-right`}>Còn nợ</th><th className={thCls}>Hạn trả</th><th className={thCls}>Trạng thái</th></tr></thead>
          <tbody>
            {payables.data.map((p) => (
              <tr key={p.id} className="border-t border-sand-soft hover:bg-sand/60 transition-colors">
                <td className={tdCls}>{supplierName.get(p.supplier_id) ?? "—"}</td>
                <td className={`${tdCls} font-mono text-xs`}>{sourceLabel(p)}</td>
                <td className={tdCls}>{lineLabel(p.business_line_id)}</td>
                <td className={`${tdCls} text-right font-mono`}>{p.qty == null ? "—" : formatNumber(p.qty)}</td>
                <td className={`${tdCls} text-right font-mono`}>{p.unit_price == null ? "—" : formatVND(p.unit_price)}</td>
                <td className={`${tdCls} text-right font-mono font-medium text-sand-ink`}>{formatVND(p.amount)}</td>
                <td className={`${tdCls} text-right font-mono text-emerald-700`}>{formatVND(p.amount_paid)}</td>
                <td className={`${tdCls} text-right font-mono font-medium text-rose-700`}>{formatVND(Number(p.amount) - Number(p.amount_paid))}</td>
                <td className={tdCls}>{formatDate(p.due_date)}<DebtTerms debt={p} kind="PAYABLE" editable={canEditTerms} /></td>
                <td className={tdCls}><StatusBadge status={p.status} /></td>
              </tr>
            ))}
          </tbody>
        </TableWrap>
      )}

      {!readOnly && (
      <div className="mt-6 grid gap-6 lg:grid-cols-2">
        <Card title="Ghi nhận thanh toán cho nhà cung cấp (PC)">
          <form action={recordPayablePaymentAction} className="space-y-3">
            <div><label className={labelCls}>Khoản phải trả đang mở *</label>
              <select name="payable_id" required className={inputCls}>
                <option value="">— Chọn —</option>
                {open.map((p) => (
                  <option key={p.id} value={p.id}>
                    {supplierName.get(p.supplier_id)} — {sourceLabel(p)} — còn nợ {formatVND(Number(p.amount) - Number(p.amount_paid))}
                  </option>
                ))}
              </select></div>
            <div className="grid grid-cols-2 gap-3">
              <div><label className={labelCls}>Số tiền *</label><input name="amount" type="number" step="1" required className={inputCls} /></div>
              <div><label className={labelCls}>Phương thức</label>
                <select name="method" className={inputCls}><option value="BANK">Chuyển khoản</option><option value="CASH">Tiền mặt</option></select></div>
            </div>
            <div><label className={labelCls}>Quỹ tiền *</label>
              <select name="fund_id" required className={inputCls}>
                <option value="">— Chọn —</option>
                {activeFunds.map((f) => (
                  <option key={f.id} value={f.id}>{f.name} — {f.kind === "CASH" ? "Tiền mặt" : "Ngân hàng"}</option>
                ))}
              </select>
              {!hasBankFund && <p className="mt-1 text-xs text-sand-muted">Chưa có tài khoản ngân hàng — thêm ở Cài đặt → Quỹ tiền.</p>}
            </div>
            <div><label className={labelCls}>Ngày thanh toán</label><DateInput name="payment_date" className={inputCls} /></div>
            <SubmitButton className={`${btnCls} w-full`}>Ghi nhận thanh toán</SubmitButton>
          </form>
        </Card>

        <Card title="Tạo đợt chốt sổ (DS) cho một nhà cung cấp">
          <form action={createSettlementAction} className="space-y-3">
            <input type="hidden" name="party_kind" value="SUPPLIER" />
            <div><label className={labelCls}>Nhà cung cấp *</label>
              <select name="supplier_id" required className={inputCls}>
                <option value="">— Chọn —</option>
                {suppliers.data.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
              </select></div>
            <div className="grid grid-cols-2 gap-3">
              <div><label className={labelCls}>Từ ngày</label><DateInput name="period_from" className={inputCls} /></div>
              <div><label className={labelCls}>Đến ngày</label><DateInput name="period_to" className={inputCls} /></div>
            </div>
            <div className="space-y-1">
              <p className={labelCls}>Các khoản phải trả chưa trả hết đưa vào đợt chốt sổ (của nhà cung cấp ở trên)</p>
              {open.map((p) => (
                <label key={p.id} className="flex items-center gap-2 text-sm">
                  <input type="checkbox" name="payable_id" value={p.id} className="h-4 w-4" />
                  {supplierName.get(p.supplier_id)} — {sourceLabel(p)} — còn nợ {formatVND(Number(p.amount) - Number(p.amount_paid))}, hạn {formatDate(p.due_date)}
                </label>
              ))}
            </div>
            <SubmitButton className={`${btnCls} w-full`}>Tạo đợt chốt sổ</SubmitButton>
          </form>
        </Card>
      </div>
      )}

      {supplierSettlements.length > 0 && (
        <div className="mt-6">
          <h2 className="mb-3 text-sm font-semibold text-sand-ink">Các đợt chốt sổ</h2>
          <TableWrap>
            <thead><tr><th className={thCls}>Mã</th><th className={thCls}>Nhà cung cấp</th><th className={thCls}>Kỳ</th><th className={`${thCls} text-right`}>Tổng</th><th className={thCls}>Trạng thái</th></tr></thead>
            <tbody>
              {supplierSettlements.map((s) => (
                <tr key={s.id} className="border-t border-sand-soft hover:bg-sand/60 transition-colors">
                  <td className={`${tdCls} font-mono text-xs font-semibold text-sand-ink`}>{s.doc_code}</td>
                  <td className={tdCls}>{supplierName.get(s.supplier_id) ?? "—"}</td>
                  <td className={tdCls}>{formatDate(s.period_from)} → {formatDate(s.period_to)}</td>
                  <td className={`${tdCls} text-right font-mono font-medium text-sand-ink`}>{formatVND(s.total_amount)}</td>
                  <td className={tdCls}><StatusBadge status={s.status} /></td>
                </tr>
              ))}
            </tbody>
          </TableWrap>
        </div>
      )}

      {/* P3: lịch sử chi tiền + phân bổ theo ngành, chi tiền đợt chốt sổ, đảo bút toán. */}
      <PaymentHistory
        kind="OUT"
        partyKind="SUPPLIER"
        payments={payments.data}
        settlementPayments={settlementPayments.data}
        settlements={supplierSettlements}
        funds={activeFunds}
        role={profile.data?.role}
        returnTo="/payables"
      />
      </>
      )}
    </>
  );
}
