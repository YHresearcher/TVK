"use client";

import { useEffect, useState } from "react";

/**
 * Tóm tắt VAT đầu vào theo thời gian thực trên form phiếu nhập mua (PN).
 * Đọc trực tiếp các ô qty / unit_cost / vat_rate trong cùng form (lắng
 * nghe input + change trên form nên dòng thêm/xoá sau vẫn tính đúng),
 * không giữ state riêng về dòng hàng.
 *
 * Trước-thuế = sum(qty * unit_cost) — giá vốn chưa VAT; VAT =
 * ROUND(trước-thuế * vat_rate / 100, 2); tổng = trước-thuế + VAT —
 * cùng công thức confirm_purchase_receipt (migration 0036).
 */
export default function PurchaseVatSummary() {
  const [totals, setTotals] = useState({ beforeTax: 0, vat: 0, total: 0, rate: 8 });

  useEffect(() => {
    const host = document.querySelector("[data-purchase-vat-summary]");
    const form = host?.closest("form");
    if (!form) return;
    const compute = () => {
      const qtys = Array.from(form.querySelectorAll<HTMLInputElement>('input[name="qty"]'));
      const costs = Array.from(form.querySelectorAll<HTMLInputElement>('input[name="unit_cost"]'));
      let beforeTax = 0;
      qtys.forEach((q, i) => {
        const qty = Number(q.value) || 0;
        const cost = Number(costs[i]?.value) || 0;
        if (qty > 0 && cost >= 0) beforeTax += qty * cost;
      });
      const rateRaw = form.querySelector<HTMLInputElement>('input[name="vat_rate"]')?.value;
      const rate = rateRaw === "" || rateRaw === undefined ? 8 : Number(rateRaw) || 0;
      const vat = Math.round(beforeTax * rate) / 100;
      setTotals({ beforeTax, vat, total: beforeTax + vat, rate });
    };
    compute();
    form.addEventListener("input", compute);
    form.addEventListener("change", compute);
    return () => {
      form.removeEventListener("input", compute);
      form.removeEventListener("change", compute);
    };
  }, []);

  const fmt = (n: number) => n.toLocaleString("vi-VN");
  return (
    <div data-purchase-vat-summary className="rounded-md border border-slate-200 bg-slate-50 px-3 py-2 text-sm text-slate-700">
      <p className="font-medium">Tóm tắt hoá đơn mua (giá vốn chưa VAT)</p>
      <p>
        Trước thuế: <strong>{fmt(totals.beforeTax)}đ</strong>
        {" · "}VAT {totals.rate}%: <strong>{fmt(totals.vat)}đ</strong>
        {" · "}Tổng phải trả: <strong>{fmt(totals.total)}đ</strong>
      </p>
      <p className="text-xs text-slate-500">
        Đơn giá vốn nhập chưa VAT; khoản phải trả khi xác nhận = tổng đã gồm VAT.
      </p>
    </div>
  );
}
