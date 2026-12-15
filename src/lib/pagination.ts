import type { AnyRow } from "@/lib/types";

/** Mỗi truy vấn phải sắp xếp theo khóa duy nhất trước khi phân trang. */
export async function fetchAllPages(
  buildPage: (from: number, to: number) => PromiseLike<{ data: AnyRow[] | null; error: { message: string } | null }>,
  pageSize = 1000,
): Promise<AnyRow[]> {
  const rows: AnyRow[] = [];
  for (let from = 0; ; from += pageSize) {
    const { data, error } = await buildPage(from, from + pageSize - 1);
    if (error) {
      console.error("Lỗi đọc cơ sở dữ liệu", error.message);
      throw new Error("Không tải được dữ liệu. Vui lòng thử lại.");
    }
    const page = data ?? [];
    rows.push(...page);
    if (page.length < pageSize) return rows;
  }
}

/** Giữ URL truy vấn theo danh sách mã ở kích thước nhỏ. */
export function chunkIds(ids: string[], size = 200): string[][] {
  const chunks: string[][] = [];
  for (let i = 0; i < ids.length; i += size) chunks.push(ids.slice(i, i + size));
  return chunks;
}

export async function fetchRowsByIds(
  ids: string[],
  buildPage: (ids: string[], from: number, to: number) => PromiseLike<{ data: AnyRow[] | null; error: { message: string } | null }>,
): Promise<AnyRow[]> {
  const rows: AnyRow[] = [];
  for (const chunk of chunkIds(ids)) {
    rows.push(...await fetchAllPages((from, to) => buildPage(chunk, from, to)));
  }
  return rows;
}
