# Bloxorz payments backend

Mali FastAPI servis koji igri omogućava plaćanje preko Payten MSU Hosted Payment Page (HPP).
Za sada se prodaje samo jednokratni `revive`.

## Pokretanje

Potreban je Python 3.10+.

```powershell
cd backend
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
copy .env.example .env      # pa upisati MSU kredencijale
.\.venv\Scripts\python.exe -m uvicorn app.main:app --reload --port 8000
```

Swagger stranica za ručno testiranje: http://localhost:8000/docs

## Endpointi

| Ruta | Ko je zove | Šta radi |
|---|---|---|
| `GET /api/products` | igra | katalog proizvoda |
| `POST /api/orders` `{"playerId", "productId"}` | igra | pravi order i vraća `{orderId, paymentUrl, status}` |
| `GET /api/orders/{orderId}` | igra (polling) | `{orderId, productId, status, message}`; status je `PENDING`, `PAID` ili `FAILED` |
| `POST /pay/return` | browser igrača, preko MSU | prima rezultat plaćanja i prikazuje stranicu „vrati se u igru" |

## Tok kupovine

1. Igra pozove `POST /api/orders` i otvori `paymentUrl` u browseru.
2. Igrač plati na Payten strani i MSU ga vrati na `/pay/return`.
3. Backend proveri rezultat preko `QUERYTRANSACTION` i upiše `PAID` ili `FAILED`.
4. Igra na svake 2 s zove `GET /api/orders/{orderId}`. Kad vidi `PAID`, primeni revive.

Ako igrač zatvori tab pre povratka, `GET /api/orders/{orderId}` sam pita MSU (najviše jednom u 5 s).

## Napomene

- `MERCHANTPASSWORD` i `MSU_SECRET_KEY` postoje samo u `.env`, a `.env` se ne commituje.
- Ako `MSU_SECRET_KEY` nije podešen, potpis `sdSha512` se ne proverava. Plaćanje se i dalje potvrđuje preko `QUERYTRANSACTION`.
- MSU mora da vidi `PUBLIC_BASE_URL` iz browsera igrača. Ako ne prihvata `localhost`, koristiti tunel (`cloudflared tunnel --url http://localhost:8000`) i njegov URL upisati u `PUBLIC_BASE_URL`.
- Baza je fajl `payments.db` (SQLite) i pravi se sama pri pokretanju.
