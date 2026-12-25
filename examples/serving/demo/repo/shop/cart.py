from shop.pricing import line_total


def cart_total(lines):
    """lines: a list of (name, unit price in cents, quantity)."""
    return sum(line_total(price, quantity) for _, price, quantity in lines)
