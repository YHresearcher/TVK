"use client";

import { useState } from "react";
import { btnGhostCls } from "@/components/ui";
import SubmitButton from "@/components/SubmitButton";

/**
 * Nút xoá phiếu nhập / mua dịch vụ NHÁP — chỉ Chủ cửa hàng thấy (quyền kiểm tra lại phía server).
 * Xác nhận 2 bước ngay trên trang, KHÔNG dùng window.confirm: hộp thoại
 * trình duyệt có thể bị chặn/tự huỷ lặng lẽ làm nút trông như không chạy
 * (lỗi 21/12/2026 ở nút xoá phiếu phân bổ, sửa cùng cách ở đây).
 * Lỗi phía server đã quay lại trang kèm thông báo đỏ (deleteReceiptAction /
 * deleteServicePurchaseAction redirect ?error=...).
 */
export default function DeleteReceiptButton({
  receiptId,
  kind,
  tab,
  docCode,
  action,
}: {
  receiptId: string;
  kind: "PN" | "NK" | "DV";
  tab: string;
  docCode: string;
  action: (formData: FormData) => Promise<void>;
}) {
  const [confirming, setConfirming] = useState(false);
  const confirmText =
    kind === "DV"
      ? `Xoá hẳn phiếu ${docCode}? Phiếu và các dòng dịch vụ của nó sẽ biến mất. Không khôi phục được.`
      : `Xoá hẳn phiếu ${docCode}? Phiếu, các lô và biến động nhập của nó sẽ biến mất. Không khôi phục được.`;
  if (!confirming) {
    return (
      <button type="button" className={btnGhostCls} onClick={() => setConfirming(true)}>
        Xoá
      </button>
    );
  }
  return (
    <form action={action} className="flex flex-wrap items-center gap-2">
      <input type="hidden" name="id" value={receiptId} />
      <input type="hidden" name="kind" value={kind} />
      <input type="hidden" name="tab" value={tab} />
      <span className="text-sm text-red-700">{confirmText}</span>
      <SubmitButton className="inline-flex min-h-[44px] items-center justify-center rounded-lg bg-red-600 px-3.5 py-2 text-xs font-medium text-white shadow-sm hover:bg-red-500 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-red-600 transition-colors">
        Xác nhận xoá
      </SubmitButton>
      <button type="button" className={btnGhostCls} onClick={() => setConfirming(false)}>
        Huỷ
      </button>
    </form>
  );
}
