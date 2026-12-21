"use client";

import { useState } from "react";
import { btnGhostCls } from "@/components/ui";
import SubmitButton from "@/components/SubmitButton";

/**
 * Nút xoá phiếu phân bổ NHÁP — chỉ hiện khi phiếu còn DRAFT (quyền kiểm tra lại phía server).
 * Xác nhận 2 bước ngay trên trang, KHÔNG dùng window.confirm: hộp thoại
 * trình duyệt có thể bị chặn/tự huỷ lặng lẽ làm nút trông như không chạy
 * (lỗi 21/12/2026, phiếu PB-2612-0007/0005 bấm xoá không có phản ứng).
 */
export default function DeleteAllocationButton({
  allocationId,
  docCode,
  action,
}: {
  allocationId: string;
  docCode: string;
  action: (formData: FormData) => Promise<void>;
}) {
  const [confirming, setConfirming] = useState(false);
  if (!confirming) {
    return (
      <button type="button" className={btnGhostCls} onClick={() => setConfirming(true)}>
        Xoá phiếu nháp
      </button>
    );
  }
  return (
    <form action={action} className="flex flex-wrap items-center gap-2">
      <input type="hidden" name="id" value={allocationId} />
      <span className="text-sm text-red-700">
        Xoá hẳn phiếu nháp {docCode}? Không khôi phục được.
      </span>
      <SubmitButton className="inline-flex min-h-[44px] items-center justify-center rounded-lg bg-red-600 px-3.5 py-2 text-xs font-medium text-white shadow-sm hover:bg-red-500 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-red-600 transition-colors">
        Xác nhận xoá
      </SubmitButton>
      <button type="button" className={btnGhostCls} onClick={() => setConfirming(false)}>
        Huỷ
      </button>
    </form>
  );
}
