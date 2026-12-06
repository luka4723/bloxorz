"""Lazni Payten MSU za razvoj bez kredencijala (MSU_MOCK=1 u .env).

Umesto Payten stranice za placanje igrac dobija nasu stranicu sa dugmadima
"Plati" i "Odbij". Ostatak toka je isti kao sa pravim MSU: browser ide na
/pay/return, a potvrda ide preko query_transactions. Stanje je samo u memoriji.
"""

import hashlib
import html
import secrets

from fastapi import APIRouter, Form, HTTPException
from fastapi.responses import HTMLResponse

from . import config

router = APIRouter(prefix="/mock")

_sessions: dict[str, dict] = {}            # sessionToken -> order
_transactions: dict[str, list[dict]] = {}  # merchantPaymentId -> transakcije


def create_session(order: dict) -> str:
    token = secrets.token_hex(16)
    _sessions[token] = dict(order)
    return token


def payment_url(token: str) -> str:
    return f"{config.PUBLIC_BASE_URL}/mock/pay/{token}"


def query(order_id: str) -> list[dict]:
    return list(_transactions.get(order_id, []))


def _sign(fields: dict[str, str]) -> str:
    raw = "|".join([fields["merchantPaymentId"], fields["customerId"], fields["sessionToken"],
                    fields["responseCode"], fields["random"], config.MSU_SECRET_KEY])
    return hashlib.sha512(raw.encode("utf-8")).hexdigest()


_STYLE = """<style>
  body { font-family: system-ui, sans-serif; background: #14161c; color: #eee;
         display: flex; align-items: center; justify-content: center; height: 100vh; margin: 0; }
  main { text-align: center; }
  button { font-size: 1.2rem; padding: .6rem 1.6rem; margin: .5rem; cursor: pointer; }
</style>"""


@router.get("/pay/{token}", response_class=HTMLResponse)
def pay_page(token: str):
    order = _sessions.get(token)
    if not order:
        raise HTTPException(404, "invalid session")
    t = html.escape(token)
    return f"""<!DOCTYPE html><html><head><meta charset="utf-8"><title>Mock MSU</title>{_STYLE}</head>
<body><main>
<h1>MOCK placanje</h1>
<p>{html.escape(order["product_id"])}: {html.escape(order["amount"])} {html.escape(order["currency"])}</p>
<form method="post" action="/mock/pay/{t}">
  <button name="outcome" value="approve">Plati</button>
  <button name="outcome" value="decline">Odbij</button>
</form>
</main></body></html>"""


@router.post("/pay/{token}", response_class=HTMLResponse)
def pay_submit(token: str, outcome: str = Form(...)):
    order = _sessions.get(token)
    if not order:
        raise HTTPException(404, "invalid session")
    approved = outcome == "approve"
    tran_id = secrets.token_hex(8)
    _transactions.setdefault(order["id"], []).append({
        "pgTranId": tran_id,
        "transactionType": "SALE",
        "transactionStatus": "AP" if approved else "FA",
        "amount": order["amount"],
        "currency": order["currency"],
    })
    fields = {
        "merchantPaymentId": order["id"],
        "customerId": order["player_id"],
        "sessionToken": token,
        "responseCode": "00" if approved else "99",
        "responseMsg": "Approved" if approved else "Declined",
        "pgTranId": tran_id,
        "random": secrets.token_hex(8),
    }
    if not approved:
        fields["errorCode"] = "ERR20051"
    if config.MSU_SECRET_KEY:
        fields["sdSha512"] = _sign(fields)
    inputs = "".join(
        f'<input type="hidden" name="{html.escape(k)}" value="{html.escape(v)}">' for k, v in fields.items()
    )
    # Kao pravi MSU: browser sam salje rezultat na RETURNURL
    return f"""<!DOCTYPE html><html><body onload="document.forms[0].submit()">
<form method="post" action="{html.escape(config.PUBLIC_BASE_URL)}/pay/return">{inputs}</form>
</body></html>"""
