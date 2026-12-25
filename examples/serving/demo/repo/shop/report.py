from shop.pricing import line_total


def rows(lines):
    return [f"{name:<12}{quantity:>4}{line_total(price, quantity) / 100:>10.2f}"
            for name, price, quantity in lines]
