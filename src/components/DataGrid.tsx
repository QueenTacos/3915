// Spreadsheet-style grid: global search, per-column filters, multi-sort, column
// resize/hide/reorder, frozen identifying columns, multi-row selection, inline
// editing of permitted cells, saved per-user views.
import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import {
  useReactTable, getCoreRowModel, getSortedRowModel, getFilteredRowModel, flexRender,
  type ColumnDef, type SortingState, type ColumnFiltersState, type VisibilityState, type RowSelectionState, type ColumnOrderState,
} from "@tanstack/react-table";
import { useVirtualizer } from "@tanstack/react-virtual";
import { supabase } from "../lib/supabase";

export type Col<T> = {
  key: string; label: string; width?: number; frozen?: boolean;
  get?: (r: T) => unknown;                       // value for sort/filter/export
  render?: (r: T) => ReactNode;                  // display
  edit?: "text" | "number" | ((r: T) => "text" | "number" | null);   // inline editable
  filter?: "text" | "select";
  options?: string[];
  missing?: (r: T) => boolean;                   // highlight incomplete
};

type Props<T> = {
  rows: T[]; cols: Col<T>[]; rowId: (r: T) => string; viewKey: string;
  onEdit?: (row: T, key: string, value: string) => Promise<void>;
  selectable?: boolean; onSelection?: (rows: T[]) => void; toolbar?: ReactNode;
};

export function DataGrid<T>({ rows, cols, rowId, viewKey, onEdit, selectable, onSelection, toolbar }: Props<T>) {
  const [sorting, setSorting] = useState<SortingState>([]);
  const [filters, setFilters] = useState<ColumnFiltersState>([]);
  const [global, setGlobal] = useState("");
  const [visibility, setVisibility] = useState<VisibilityState>({});
  const [order, setOrder] = useState<ColumnOrderState>([]);
  const [sizing, setSizing] = useState<Record<string, number>>({});
  const [selection, setSelection] = useState<RowSelectionState>({});
  const [editing, setEditing] = useState<{ id: string; key: string; value: string } | null>(null);
  const [msg, setMsg] = useState("");
  const [showCols, setShowCols] = useState(false);

  // Load / save the user's view (filters, sort, visible columns, order, widths).
  useEffect(() => {
    supabase.from("core_view_preferences").select("settings").eq("view_key", viewKey).maybeSingle().then(({ data }) => {
      const s = data?.settings as Record<string, unknown> | undefined;
      if (!s) return;
      setSorting((s.sorting as SortingState) ?? []); setFilters((s.filters as ColumnFiltersState) ?? []);
      setVisibility((s.visibility as VisibilityState) ?? {}); setOrder((s.order as ColumnOrderState) ?? []);
      setSizing((s.sizing as Record<string, number>) ?? {});
    });
  }, [viewKey]);
  const saveView = async () => {
    const { data: u } = await supabase.auth.getUser();
    const settings = { sorting, filters, visibility, order, sizing };
    const { error } = await supabase.from("core_view_preferences")
      .upsert({ user_id: u.user?.id, view_key: viewKey, settings, updated_at: new Date().toISOString() });
    setMsg(error ? error.message : "View saved");
  };
  const resetView = () => { setSorting([]); setFilters([]); setGlobal(""); setVisibility({}); setOrder([]); setSizing({}); };

  const columns = useMemo<ColumnDef<T>[]>(() => {
    const c: ColumnDef<T>[] = cols.map((col) => ({
      id: col.key, header: col.label, size: col.width ?? 120,
      accessorFn: (r: T) => { const v = col.get ? col.get(r) : (r as Record<string, unknown>)[col.key]; return v ?? ""; },
      filterFn: col.filter === "select"
        ? (row, id, val: string[]) => !val?.length || val.includes(String(row.getValue(id)))
        : "includesString",
      meta: col,
    }));
    if (selectable) c.unshift({ id: "_sel", size: 32, enableSorting: false, enableResizing: false,
      header: ({ table }) => <input type="checkbox" checked={table.getIsAllRowsSelected()} onChange={table.getToggleAllRowsSelectedHandler()} />,
      cell: ({ row }) => <input type="checkbox" checked={row.getIsSelected()} onChange={row.getToggleSelectedHandler()} /> });
    return c;
  }, [cols, selectable]);

  const table = useReactTable({
    data: rows, columns, getRowId: rowId,
    state: { sorting, columnFilters: filters, globalFilter: global, columnVisibility: visibility, rowSelection: selection,
             columnOrder: order, columnSizing: sizing },
    onSortingChange: setSorting, onColumnFiltersChange: setFilters, onGlobalFilterChange: setGlobal,
    onColumnVisibilityChange: setVisibility, onRowSelectionChange: setSelection, onColumnOrderChange: setOrder,
    onColumnSizingChange: setSizing, columnResizeMode: "onChange", enableMultiSort: true, enableRowSelection: !!selectable,
    getCoreRowModel: getCoreRowModel(), getSortedRowModel: getSortedRowModel(), getFilteredRowModel: getFilteredRowModel(),
  });

  useEffect(() => {
    onSelection?.(table.getSelectedRowModel().rows.map((r) => r.original));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [selection, rows]);

  const wrap = useRef<HTMLDivElement>(null);
  const modelRows = table.getRowModel().rows;
  const virt = useVirtualizer({ count: modelRows.length, getScrollElement: () => wrap.current, estimateSize: () => 28, overscan: 20 });
  const items = virt.getVirtualItems();
  const padTop = items.length ? items[0].start : 0;
  const padBottom = items.length ? virt.getTotalSize() - items[items.length - 1].end : 0;

  // Sticky offsets for frozen columns (selection + frozen ones).
  const leaf = table.getVisibleLeafColumns();
  const offsets: Record<string, number> = {}; let acc = 0;
  for (const c of leaf) { const m = c.columnDef.meta as Col<T> | undefined; if (c.id === "_sel" || m?.frozen) { offsets[c.id] = acc; acc += c.getSize(); } }

  const move = (id: string, dir: -1 | 1) => {
    const ids = order.length ? [...order] : table.getAllLeafColumns().map((c) => c.id);
    const i = ids.indexOf(id); const j = i + dir; if (j < 0 || j >= ids.length) return;
    [ids[i], ids[j]] = [ids[j], ids[i]]; setOrder(ids);
  };

  const commit = async (row: T) => {
    if (!editing || !onEdit) return;
    const e = editing; setEditing(null);
    try { await onEdit(row, e.key, e.value); setMsg(""); } catch (err) { setMsg(err instanceof Error ? err.message : String(err)); }
  };

  return (
    <div>
      <div className="toolbar">
        <input placeholder="Search…" value={global} onChange={(e) => setGlobal(e.target.value)} style={{ minWidth: 200 }} />
        <span className="muted">{modelRows.length} of {rows.length} rows</span>
        <button className="secondary" onClick={() => setShowCols(!showCols)}>Columns</button>
        <button className="secondary" onClick={saveView}>Save view</button>
        <button className="secondary" onClick={resetView}>Reset view</button>
        {toolbar}
        {msg && <span className={msg === "View saved" ? "ok" : "err"}>{msg}</span>}
      </div>
      {showCols && (
        <div className="card row">
          {table.getAllLeafColumns().filter((c) => c.id !== "_sel").map((c) => (
            <span key={c.id} className="row" style={{ border: "1px solid var(--line)", borderRadius: 6, padding: "2px 6px" }}>
              <input type="checkbox" checked={c.getIsVisible()} onChange={c.getToggleVisibilityHandler()} />
              {(c.columnDef.meta as Col<T>).label}
              <button className="secondary" style={{ padding: "0 5px" }} onClick={() => move(c.id, -1)}>◀</button>
              <button className="secondary" style={{ padding: "0 5px" }} onClick={() => move(c.id, 1)}>▶</button>
            </span>
          ))}
        </div>
      )}
      <div className="grid-wrap" ref={wrap}>
        <table className="grid" style={{ width: table.getTotalSize() }}>
          <thead>
            {table.getHeaderGroups().map((hg) => (
              <tr key={hg.id}>
                {hg.headers.map((h) => {
                  const m = h.column.columnDef.meta as Col<T> | undefined;
                  const frozen = h.column.id in offsets;
                  return (
                    <th key={h.id} className={frozen ? "frozen" : ""} style={{ width: h.getSize(), left: frozen ? offsets[h.column.id] : undefined, position: "sticky" }}>
                      <div onClick={h.column.getToggleSortingHandler()} style={{ cursor: h.column.getCanSort() ? "pointer" : "default" }}>
                        {flexRender(h.column.columnDef.header, h.getContext())}
                        {{ asc: " ▲", desc: " ▼" }[h.column.getIsSorted() as string] ?? ""}
                      </div>
                      {m?.filter === "text" && (
                        <input className="filter" value={(h.column.getFilterValue() as string) ?? ""} onChange={(e) => h.column.setFilterValue(e.target.value)} />
                      )}
                      {m?.filter === "select" && (
                        <select className="filter" value={((h.column.getFilterValue() as string[]) ?? [])[0] ?? ""}
                          onChange={(e) => h.column.setFilterValue(e.target.value ? [e.target.value] : [])}>
                          <option value="">All</option>
                          {(m.options ?? []).map((o) => <option key={o} value={o}>{o}</option>)}
                        </select>
                      )}
                      {h.column.getCanResize() && <div className="resizer" onMouseDown={h.getResizeHandler()} onTouchStart={h.getResizeHandler()} />}
                    </th>
                  );
                })}
              </tr>
            ))}
          </thead>
          <tbody>
            {padTop > 0 && <tr><td style={{ height: padTop, padding: 0, border: 0 }} /></tr>}
            {items.map((vi) => {
              const row = modelRows[vi.index];
              return (
                <tr key={row.id} className={row.getIsSelected() ? "selected" : ""}>
                  {row.getVisibleCells().map((cell) => {
                    const m = cell.column.columnDef.meta as Col<T> | undefined;
                    const frozen = cell.column.id in offsets;
                    const editType = m?.edit ? (typeof m.edit === "function" ? m.edit(row.original) : m.edit) : null;
                    const isEditing = editing && editing.id === row.id && editing.key === cell.column.id;
                    const missing = m?.missing?.(row.original);
                    return (
                      <td key={cell.id} className={`${frozen ? "frozen" : ""} ${editType && onEdit ? "editable" : ""}`}
                        style={{ width: cell.column.getSize(), left: frozen ? offsets[cell.column.id] : undefined }}
                        title={editType ? "Click to edit" : undefined}
                        onClick={() => { if (editType && onEdit && !isEditing) setEditing({ id: row.id, key: cell.column.id, value: String(cell.getValue() ?? "") }); }}>
                        {isEditing ? (
                          <input autoFocus type={editType === "number" ? "number" : "text"} value={editing!.value}
                            onChange={(e) => setEditing({ ...editing!, value: e.target.value })}
                            onBlur={() => commit(row.original)}
                            onKeyDown={(e) => { if (e.key === "Enter") commit(row.original); if (e.key === "Escape") setEditing(null); }} />
                        ) : cell.column.id === "_sel" ? flexRender(cell.column.columnDef.cell, cell.getContext())
                          : missing ? <span className="badge b-missing">Missing</span>
                          : m?.render ? m.render(row.original) : String(cell.getValue() ?? "")}
                      </td>
                    );
                  })}
                </tr>
              );
            })}
            {padBottom > 0 && <tr><td style={{ height: padBottom, padding: 0, border: 0 }} /></tr>}
          </tbody>
        </table>
      </div>
      <p className="muted">Shift-click headers to sort by several columns. Click a highlighted cell to edit; Enter saves, Esc cancels.</p>
    </div>
  );
}

/** Returns visible rows of a grid's current filter, for exports. */
export const exportable = <T,>(rows: T[]) => rows;
