import html
import logging
import uuid
from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException, Request
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import HTMLResponse
from pydantic import BaseModel, Field

from . import db, msu
from .products import PRODUCTS, get_product

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
log = logging.getLogger("payments")

# Najkrace vreme izmedju dva QUERYTRANSACTION poziva za isti order (polling iz igre).
STATUS_CHECK_INTERVAL_S = 5


@asynccontextmanager
async def lifespan(_app: FastAPI):
    db.init_db()
    yield


app = FastAPI(title="Bloxorz payments", lifespan=lifespan)


class OrderCreate(BaseModel):
    playerId: str = Field(pattern=r"^[A-Za-z0-9_-]{1,64}$")
    productId: str


def _order_view(order: dict) -> dict:
    return {
        "orderId": order["id"],
        "productId": order["product_id"],
        "status": order["status"],
        "message": order["message"],
    }


def _confirm_with_msu(order: dict) -> dict:
    """Pita MSU da li je order placen i, ako jeste, prebacuje ga u PAID."""
    try:
        sale = msu.find_approved_sale(order, msu.query_transactions(order["id"]))
    except msu.MsuError:
        return order
    if sale and db.mark_paid(order["id"], sale.get("pgTranId")):
        log.info("Order %s placen (pgTranId=%s)", order["id"], sale.get("pgTranId"))
    return db.get_order(order["id"]) or order


# ---------- API za igru ----------

@app.get("/api/products")
def list_products():
    return [{"id": pid, **p} for pid, p in PRODUCTS.items()]


@app.post("/api/orders", status_code=201)
def create_order(body: OrderCreate):
    product = get_product(body.productId)
    if not product:
        raise HTTPException(404, "Nepoznat proizvod")

    order_id = uuid.uuid4().hex  # = MERCHANTPAYMENTID, 32 znaka
    db.create_order(order_id, body.playerId, body.productId, product["price"], product["currency"])
    order = db.get_order(order_id)

    try:
        token = msu.create_session_token(order)
    except msu.MsuError as e:
        db.mark_failed(order_id, "Shop trenutno ne radi.")
        raise HTTPException(502, f"MSU greska: {e.error_code}")

    db.set_session_token(order_id, token)
    return {"orderId": order_id, "paymentUrl": msu.payment_url(token), "status": "PENDING"}


@app.get("/api/orders/{order_id}")
def get_order(order_id: str):
    order = db.get_order(order_id)
    if not order:
        raise HTTPException(404, "Nepoznat order")
    if order["status"] == "PENDING" and db.claim_status_check(order_id, STATUS_CHECK_INTERVAL_S):
        order = _confirm_with_msu(order)
    return _order_view(order)


# ---------- RETURNURL: ovde MSU vraca browser igraca ----------

def _page(title: str, text: str, status_code: int = 200) -> HTMLResponse:
    body = f"""<!DOCTYPE html>
<html lang="sr"><head><meta charset="utf-8"><title>{html.escape(title)}</title>
<style>
  body {{ font-family: system-ui, sans-serif; background: #14161c; color: #eee;
         display: flex; align-items: center; justify-content: center; height: 100vh; margin: 0; }}
  main {{ text-align: center; }}
  h1 {{ font-size: 2.5rem; margin-bottom: .5rem; }}
</style></head>
<body><main><h1>{html.escape(title)}</h1><p>{html.escape(text)}</p></main></body></html>"""
    return HTMLResponse(body, status_code=status_code)


def _handle_return(form: dict[str, str]) -> HTMLResponse:
    order = db.get_order(form.get("merchantPaymentId", ""))
    if not order:
        return _page("Nepoznata porudzbina", "Vrati se u igru.", 404)

    signature_ok = msu.verify_signature(form)
    if signature_ok is None:
        log.warning("MSU_SECRET_KEY nije podesen, potpis za %s nije proveren", order["id"])
    if signature_ok is False or form.get("sessionToken") != order["session_token"]:
        # Ne menjamo nista. Ako je placanje stvarno proslo, polling iz igre ce ga potvrditi.
        log.warning("Neispravan rezultat na RETURNURL za order %s", order["id"])
        return _page("Provera nije uspela", "Vrati se u igru, status placanja se proverava.", 400)

    if order["status"] != "PAID":
        order = _confirm_with_msu(order)

    if order["status"] == "PAID":
        return _page("Placeno!", "Vrati se u igru.")

    if form.get("responseCode") == "00":
        # Banka jos nije potvrdila (moze trajati do 180 s). Igra ce nastaviti da proverava.
        return _page("Placanje se obradjuje", "Vrati se u igru.")

    message = msu.player_message(form.get("errorCode"))
    db.mark_failed(order["id"], message)
    return _page("Placanje odbijeno", f"{message} Vrati se u igru.")


@app.post("/pay/return", response_class=HTMLResponse)
async def pay_return(request: Request):
    form = {k: str(v) for k, v in (await request.form()).items()}
    return await run_in_threadpool(_handle_return, form)
