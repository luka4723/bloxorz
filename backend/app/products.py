"""Katalog proizvoda. Cene postoje samo ovde; igra salje samo productId.

Novi proizvod = novi red u PRODUCTS.
"""

PRODUCTS: dict[str, dict] = {
    "revive": {"name": "Revive", "price": "99.00", "currency": "RSD"},
    "colors": {"name": "Boje", "price": "99.00", "currency": "RSD"},
}


def get_product(product_id: str) -> dict | None:
    return PRODUCTS.get(product_id)
