"use client";

import { useEffect, useRef, useState } from "react";
import { formatDate, parseDateInput } from "@/lib/format";

/**
 * Ô nhập ngày duy nhất của hệ thống: luôn hiển thị và nhận dd/mm/yyyy
 * (placeholder "dd/mm/yyyy"), bất kể locale của trình duyệt. Ô <input
 * type="date"> gốc hiển thị theo locale trình duyệt (en-US → mm/dd/yyyy)
 * nên không dùng nữa.
 *
 * Giá trị gửi đi / trả về cho cha luôn là yyyy-mm-dd (ISO):
 * - Form server action / GET: ô ẩn <input type="hidden" name={name}>
 *   mang ISO, ô text hiện không có name nên không gửi dd/mm/yyyy lên
 *   server. (Server cũng chấp nhận dd/mm/yyyy qua parseDateInput, phòng
 *   khi có đường khác gửi text lên.)
 * - Controlled: onChange(iso) chỉ gọi khi gõ xong một ngày hợp lệ theo
 *   lịch, hoặc khi xoá trống (""); đang gõ dở / sai lịch thì không gọi,
 *   ô báo lỗi và chặn submit bằng setCustomValidity.
 */
export default function DateInput({
  name,
  value,
  defaultValue,
  onChange,
  required,
  disabled,
  className,
  placeholder = "dd/mm/yyyy",
  ariaLabel,
}: {
  /** Tên field khi dùng trong form (server action / GET). */
  name?: string;
  /** Ngày hiện tại dạng yyyy-mm-dd (controlled). */
  value?: string;
  /** Ngày ban đầu dạng yyyy-mm-dd (uncontrolled). */
  defaultValue?: string;
  /** Gọi với yyyy-mm-dd ("") khi ngày hợp lệ thay đổi / bị xoá. */
  onChange?: (iso: string) => void;
  required?: boolean;
  disabled?: boolean;
  className?: string;
  placeholder?: string;
  ariaLabel?: string;
}) {
  // Giá trị ISO đang có hiệu lực ("" = chưa chọn).
  const [iso, setIso] = useState<string>(value ?? defaultValue ?? "");
  // Text người dùng đang thấy/gõ.
  const [text, setText] = useState<string>(() =>
    formatDate(value ?? defaultValue ?? "") === "—"
      ? ""
      : formatDate(value ?? defaultValue ?? ""),
  );
  const [invalid, setInvalid] = useState(false);
  const inputRef = useRef<HTMLInputElement>(null);

  // Cha đổi value từ ngoài (vd reset form) → đồng bộ lại ô hiển thị.
  useEffect(() => {
    if (value === undefined) return;
    setIso(value);
    setText(value ? formatDate(value) : "");
    setInvalid(false);
  }, [value]);

  function applyText(next: string, commit: boolean) {
    // Chỉ cho số và "/", tự chèn "/" sau dd và mm.
    const digits = next.replace(/[^\d]/g, "").slice(0, 8);
    let shown = digits;
    if (digits.length > 4) shown = `${digits.slice(0, 2)}/${digits.slice(2, 4)}/${digits.slice(4)}`;
    else if (digits.length > 2) shown = `${digits.slice(0, 2)}/${digits.slice(2)}`;
    setText(shown);
    if (shown === "") {
      setInvalid(false);
      inputRef.current?.setCustomValidity("");
      if (iso !== "") {
        setIso("");
        onChange?.("");
      }
      return;
    }
    if (shown.length === 10) {
      const parsed = parseDateInput(shown);
      if (parsed) {
        setInvalid(false);
        inputRef.current?.setCustomValidity("");
        if (parsed !== iso) {
          setIso(parsed);
          onChange?.(parsed);
        }
      } else if (commit) {
        setInvalid(true);
        inputRef.current?.setCustomValidity(
          "Ngày không hợp lệ — nhập theo dd/mm/yyyy, vd 02/12/2026.",
        );
      }
    } else {
      // Đang gõ dở: chưa kết luận, xoá lỗi cũ.
      setInvalid(false);
      inputRef.current?.setCustomValidity("");
    }
  }

  function handleBlur() {
    if (text === "") {
      setInvalid(false);
      inputRef.current?.setCustomValidity("");
      return;
    }
    if (text.length < 10 || !parseDateInput(text)) {
      setInvalid(true);
      inputRef.current?.setCustomValidity(
        "Ngày không hợp lệ — nhập theo dd/mm/yyyy, vd 02/12/2026.",
      );
      inputRef.current?.reportValidity();
    }
  }

  return (
    <>
      <input
        ref={inputRef}
        type="text"
        inputMode="numeric"
        autoComplete="off"
        value={text}
        placeholder={placeholder}
        aria-label={ariaLabel}
        required={required}
        disabled={disabled}
        onChange={(e) => applyText(e.target.value, false)}
        onBlur={handleBlur}
        className={`${className ?? ""}${invalid ? " border-red-500" : ""}`}
      />
      {name ? <input type="hidden" name={name} value={iso} /> : null}
    </>
  );
}
