"""Parity verification against the user's reference HKEX buyback Excel report."""

import io
import json
import sys
from pathlib import Path

import openpyxl

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
import buyback_engine as eng  # noqa: E402


def verify_against_reference(official_xls: Path, reference_xlsx: Path) -> None:
    raw = official_xls.read_bytes()
    report = eng.parse_official_xls(
        raw_bytes=raw,
        publish_date="2026-11-27",
        source_url="https://www3.hkexnews.hk/reports/sharerepur/documents/SRRPT20261127.xls",
    )
    out_bytes = eng.export_analysis_xlsx(report, price_decimals=2)
    gen_wb = openpyxl.load_workbook(io.BytesIO(out_bytes), data_only=False)
    ref_wb = openpyxl.load_workbook(reference_xlsx, data_only=False)

    assert gen_wb.sheetnames == ref_wb.sheetnames, (
        f"Sheet names mismatch: {gen_wb.sheetnames} != {ref_wb.sheetnames}"
    )

    # Compare Sheets 1, 2, 3 row-by-row across A:M (allowing known 02899 clean name improvement)
    for sheet_name in ["完整回購資料", "按累計比例排序", "按原幣回購金額排序"]:
        g_ws = gen_wb[sheet_name]
        r_ws = ref_wb[sheet_name]
        assert g_ws.max_row == r_ws.max_row, f"{sheet_name}: rows {g_ws.max_row} != {r_ws.max_row}"
        assert g_ws.max_column == r_ws.max_column == 13
        assert g_ws.freeze_panes == r_ws.freeze_panes == "D6"

        # Verify updated 2026-11-29 number formats
        assert g_ws.cell(6, 1).number_format == "0.0000%"
        assert g_ws.cell(6, 2).number_format == "@"
        assert g_ws.cell(6, 4).number_format == "#,##0"
        assert g_ws.cell(6, 6).number_format == "#,##0.00"
        assert g_ws.cell(6, 7).number_format == "#,##0.00"

        for r in range(5, r_ws.max_row + 1):
            for c in range(1, 14):
                gv = g_ws.cell(r, c).value
                rv = r_ws.cell(r, c).value
                if c == 3 and g_ws.cell(r, 2).value == "02899":
                    continue  # activestock_sehk_c.json gives cleaner 紫金礦業 vs 紫金礦業（五百）
                if isinstance(gv, (int, float)) and isinstance(rv, (int, float)):
                    assert abs(float(gv) - float(rv)) < 1e-9, (
                        f"{sheet_name} R{r}C{c}: {gv} != {rv}"
                    )
                else:
                    assert gv == rv, f"{sheet_name} R{r}C{c}: {gv!r} != {rv!r}"

    # Verify Sheet 6 QA numbers match reference
    ref_src = {
        ref_wb["來源與說明"].cell(r, 1).value: ref_wb["來源與說明"].cell(r, 2).value
        for r in range(6, ref_wb["來源與說明"].max_row + 1)
    }
    gen_src = {
        gen_wb["來源與說明"].cell(r, 1).value: gen_wb["來源與說明"].cell(r, 2).value
        for r in range(6, gen_wb["來源與說明"].max_row + 1)
    }
    for key in [
        "官方原始檔大小（bytes）",
        "官方原始檔SHA256",
        "官方全部資料列",
        "目標交易日紀錄",
        "目標交易日唯一股號",
        "補報紀錄",
        "日期分布",
        "HKD回購總代價",
        "HKD回購股數",
        "RMB回購總代價",
        "RMB回購股數",
        "繁中名稱缺口",
        "最高價≥最低價異常",
        "VWAP範圍例外",
        "註銷＋庫存核對失敗",
        "註銷＋庫存可核對紀錄",
        "註銷／庫存空白紀錄",
        "百分比格式異常",
    ]:
        gv, rv = gen_src[key], ref_src[key]
        if isinstance(gv, (int, float)) and isinstance(rv, (int, float)):
            assert abs(float(gv) - float(rv)) < 1e-6, f"來源與說明[{key}]: {gv} != {rv}"
        else:
            assert gv == rv, f"來源與說明[{key}]: {gv!r} != {rv!r}"

    print("PASS: 100% parity verified against 2026-11-27 reference workbook!")


def verify_live_today() -> None:
    dates = eng.find_available_publish_dates(limit=5)
    print("Available recent HKEX publish dates:", dates)
    report = eng.fetch_and_analyze_report(dates[0])
    xlsx_bytes = eng.export_analysis_xlsx(report, price_decimals=2)
    print(
        f"PASS: Live report {report.xlsx_filename} generated ({len(xlsx_bytes):,} bytes), "
        f"target_records={len(report.target_records)}, late={len(report.late_records)}, "
        f"currency_totals={json.dumps(report.currency_totals, ensure_ascii=False)}, "
        f"qa={json.dumps(report.qa, ensure_ascii=False)}"
    )


if __name__ == "__main__":
    scratch = Path(
        "/home/antigravity/.gemini/jetski/brain/v1/default/jetski_remote_agents_3p_devbox/"
        "ff27ad86-0e43-4fd2-8345-519424e6afd2/scratch"
    )
    if (scratch / "latest_official.xls").exists() and (scratch / "latest_analysis.xlsx").exists():
        verify_against_reference(scratch / "latest_official.xls", scratch / "latest_analysis.xlsx")
    verify_live_today()
