"""Klijent za Payten MSU API (form-urlencoded POST, JSON odgovor)."""

import hashlib
import hmac
import json
import logging
from urllib.parse import quote
from decimal import Decimal, InvalidOperation

import httpx

from . import config, mock_msu

log = logging.getLogger("msu")


class MsuError(Exception):
    def __init__(self, error_code: str, message: str):
        super().__init__(f"{error_code}: {message}")
        self.error_code = error_code
        self.message = message


def msu_call(params: dict[str, str]) -> dict:
    """Jedan MSU poziv. Vraca JSON odgovor; MsuError samo ako odgovor uopste nije stigao."""
    body = {
        "MERCHANT": config.MSU_MERCHANT,
        "MERCHANTUSER": config.MSU_MERCHANT_USER,
        "MERCHANTPASSWORD": config.MSU_MERCHANT_PASSWORD,
        **params,
    }
    action = params.get("ACTION", "?")
    try:
        res = httpx.post(config.MSU_API_URL, data=body, timeout=30)
        data = res.json()
    except (httpx.HTTPError, ValueError) as e:
        # Ne logovati body: sadrzi MERCHANTPASSWORD.
        log.error("MSU %s: nema ispravnog odgovora (%s)", action, type(e).__name__)
        raise MsuError("NETWORK", "MSU nije dostupan") from e

    log.info(
        "MSU %s: responseCode=%s errorCode=%s errorMsg=%s",
        action, data.get("responseCode"), data.get("errorCode"), data.get("errorMsg"),
    )
    return data


# Znakovi koje JavaScript encodeURI ne enkoduje. MSU trazi EXTRA enkodovan kao u
# primeru iz CitMit.pdf: encodeURI(JSON), pa jos jednom kao deo forme.
_ENCODE_URI_SAFE = ";,/?:@&=+$-_.!~*'()#"


def _extra(values: dict[str, str]) -> str:
    return quote(json.dumps(values, separators=(",", ":")), safe=_ENCODE_URI_SAFE)


# Podaci o kupcu, kao u primeru iz CitMit.pdf. 3-D Secure kod banke moze da ih trazi,
# a igra ne zna pravi email ni telefon igraca, pa se salju test vrednosti naseg tima.
CUSTOMER_EMAIL = "player@shtek-overflow.test"
CUSTOMER_NAME = "Shtek Overflow Player"
CUSTOMER_PHONE = "+381600000000"


def create_session_token(order: dict) -> str:
    if config.MSU_MOCK:
        return mock_msu.create_session(order)
    data = msu_call({
        "ACTION": "SESSIONTOKEN",
        "SESSIONTYPE": "PAYMENTSESSION",
        "MERCHANTPAYMENTID": order["id"],
        "AMOUNT": order["amount"],
        "CURRENCY": order["currency"],
        "CUSTOMER": order["player_id"],
        "CUSTOMEREMAIL": CUSTOMER_EMAIL,
        "CUSTOMERNAME": CUSTOMER_NAME,
        "CUSTOMERPHONE": CUSTOMER_PHONE,
        "RETURNURL": f"{config.PUBLIC_BASE_URL}/pay/return",
        "LANGUAGE": "en",
        # Kao u primeru iz CitMit.pdf. Igra ionako odustaje posle 10 min, a backend
        # neplacene ordere proverava najvise sat vremena.
        "SESSIONEXPIRY": "1h",
        # Bez ovoga HPP radi PREAUTH (samo rezervacija novca), a ne naplatu
        "EXTRA": _extra({"SALE": "YES"}),
    })
    token = data.get("sessionToken")
    if data.get("responseCode") != "00" or not token:
        raise MsuError(data.get("errorCode") or "UNKNOWN", data.get("errorMsg") or data.get("responseMsg") or "")
    return token


def payment_url(session_token: str) -> str:
    if config.MSU_MOCK:
        return mock_msu.payment_url(session_token)
    return config.MSU_PAYMENT_PAGE.rstrip("/") + "/" + session_token


def query_transactions(merchant_payment_id: str) -> list[dict]:
    """Transakcije za order. Prazna lista znaci 'jos nista potvrdjeno'."""
    if config.MSU_MOCK:
        return mock_msu.query(merchant_payment_id)
    data = msu_call({"ACTION": "QUERYTRANSACTION", "MERCHANTPAYMENTID": merchant_payment_id})
    if data.get("responseCode") != "00":
        return []
    return data.get("transactionList") or []


def _same_amount(a, b) -> bool:
    try:
        return Decimal(str(a)) == Decimal(str(b))
    except InvalidOperation:
        return False


def find_approved_sale(order: dict, transactions: list[dict]) -> dict | None:
    """Order je placen ako postoji SALE sa statusom AP, istim iznosom i valutom."""
    for t in transactions:
        if (
            t.get("transactionType") == "SALE"
            and t.get("transactionStatus") == "AP"
            and _same_amount(t.get("amount"), order["amount"])
            and t.get("currency", order["currency"]) == order["currency"]
        ):
            return t
    return None


def verify_signature(form: dict[str, str]) -> bool | None:
    """Provera sdSha512 sa RETURNURL-a. None ako MSU_SECRET_KEY nije podesen."""
    if not config.MSU_SECRET_KEY:
        return None
    raw = "|".join([
        form.get("merchantPaymentId", ""),
        form.get("customerId", ""),
        form.get("sessionToken", ""),
        form.get("responseCode", ""),
        form.get("random", ""),
        config.MSU_SECRET_KEY,
    ])
    expected = hashlib.sha512(raw.encode("utf-8")).hexdigest()
    # MSU salje isti potpis pod dva imena
    got = (form.get("sdSha512") or form.get("SD_SHA512") or "").lower()
    return hmac.compare_digest(got, expected)


# Poruka za igraca kad placanje ne prodje. Razlog (errorCode) mu se ne prikazuje.
DECLINED_MESSAGE = "Placanje je odbijeno."
