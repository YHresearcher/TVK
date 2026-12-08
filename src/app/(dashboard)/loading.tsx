// Khung chờ hiển thị ngay khi người dùng bấm chuyển trang, trong lúc
// máy chủ tải dữ liệu thật — tránh cảm giác trang bị "đơ".
export default function Loading() {
  return (
    <div className="animate-pulse space-y-4" aria-label="Đang tải">
      <div className="h-8 w-56 rounded bg-sand-soft" />
      <div className="h-4 w-96 max-w-full rounded bg-sand-soft" />
      <div className="h-64 rounded-xl bg-sand-soft" />
    </div>
  );
}
