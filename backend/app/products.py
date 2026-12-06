"""Katalog proizvoda. Cene postoje samo ovde; igra salje samo productId.

Novi proizvod = novi red u PRODUCTS.

kind:
- "unlock": trajno otkljucavanje. Igrac ga kupuje jednom, a backend ga vraca u
  GET /api/players/{playerId}/entitlements. Ponovna kupovina se odbija (409).
- "consumable": jednokratan (npr. revive). Svako placanje = jedan komad, igra ga
  primenjuje kad vidi PAID za taj order.
"""

PRODUCTS: dict[str, dict] = {
    "retro": {"name": "Retro Mode", "price": "99.00", "currency": "RSD", "kind": "unlock"},
    "colors": {"name": "Color Scheme", "price": "99.00", "currency": "RSD", "kind": "unlock"},
    "all_levels": {"name": "All Levels", "price": "199.00", "currency": "RSD", "kind": "unlock"},
    "revive": {"name": "Revive", "price": "99.00", "currency": "RSD", "kind": "consumable"},
}


def get_product(product_id: str) -> dict | None:
    return PRODUCTS.get(product_id)


def is_unlock(product_id: str) -> bool:
    p = PRODUCTS.get(product_id)
    return bool(p) and p["kind"] == "unlock"
