"""FastAPI server for the HKEX Share Buyback Monitor iPhone PWA."""

from __future__ import annotations

import os
from pathlib import Path
from typing import Dict, Optional, Tuple
import time
from urllib.parse import quote

from fastapi import FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse, Response
from fastapi.staticfiles import StaticFiles

import buyback_engine as eng

app = FastAPI(title="港股回購監察 API", version="1.0.0")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["GET"],
    allow_headers=["*"],
)

# Short TTL report cache so repeated tabs/downloads don't re-hit HKEXnews unnecessarily
_REPORT_CACHE: Dict[str, Tuple[float, eng.BuybackReportResult]] = {}
REPORT_CACHE_TTL = 600


def _get_cached_report(publish_date: Optional[str]) -> eng.BuybackReportResult:
    key = publish_date or "__latest__"
    now = time.time()
    hit = _REPORT_CACHE.get(key)
    if hit and (now - hit[0]) < REPORT_CACHE_TTL:
        return hit[1]
    report = eng.fetch_and_analyze_report(publish_date)
    _REPORT_CACHE[report.publish_date] = (now, report)
    if not publish_date:
        _REPORT_CACHE["__latest__"] = (now, report)
    return report


@app.get("/api/health")
def health() -> Dict[str, str]:
    return {"status": "ok", "hkt_today": eng.hkt_today().isoformat()}


@app.get("/api/dates")
def get_available_dates(limit: int = Query(default=12, ge=1, le=25)) -> JSONResponse:
    dates = eng.find_available_publish_dates(limit=limit)
    return JSONResponse({"dates": dates, "hkt_today": eng.hkt_today().isoformat()})


@app.get("/api/report")
def get_report(date: Optional[str] = Query(default=None)) -> JSONResponse:
    try:
        report = _get_cached_report(date)
        return JSONResponse(report.to_api_dict())
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


@app.get("/api/export/xlsx")
def export_xlsx(
    date: Optional[str] = Query(default=None),
    price_decimals: int = Query(default=2, ge=2, le=4),
) -> Response:
    try:
        report = _get_cached_report(date)
        xlsx_bytes = eng.export_analysis_xlsx(report, price_decimals=price_decimals)
        encoded = quote(report.xlsx_filename)
        return Response(
            content=xlsx_bytes,
            media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            headers={
                "Content-Disposition": f"attachment; filename=\"HKEX_Buyback_{report.publish_date}.xlsx\"; filename*=UTF-8''{encoded}",
                "Cache-Control": "public, max-age=300",
            },
        )
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


@app.get("/api/export/xls")
def export_raw_xls(date: Optional[str] = Query(default=None)) -> Response:
    try:
        report = _get_cached_report(date)
        encoded = quote(report.xls_filename)
        return Response(
            content=report.raw_bytes,
            media_type="application/vnd.ms-excel",
            headers={
                "Content-Disposition": f"attachment; filename=\"SRRPT{report.publish_date.replace('-', '')}.xls\"; filename*=UTF-8''{encoded}",
                "Cache-Control": "public, max-age=300",
            },
        )
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


PUBLIC_DIR = Path(__file__).resolve().parents[1] / "public"
if PUBLIC_DIR.exists():
    @app.get("/")
    def index_page() -> FileResponse:
        return FileResponse(PUBLIC_DIR / "index.html")

    app.mount("/", StaticFiles(directory=str(PUBLIC_DIR), html=True), name="public")


if __name__ == "__main__":
    import uvicorn

    port = int(os.environ.get("PORT", "8787"))
    uvicorn.run("app:app", host="0.0.0.0", port=port, reload=False)
