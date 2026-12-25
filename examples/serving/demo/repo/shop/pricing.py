"""Prices are integers, in cents."""

BULK_FROM = 10
BULK_PERCENT = 15


def line_total(unit_price, quantity):
    """Price of one order line, with the bulk discount from BULK_FROM items."""
    total = unit_price * quantity
    if quantity > BULK_FROM:
        total -= total * BULK_PERCENT // 100
    return total
