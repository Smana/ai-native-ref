import argparse
import json

from shop.cart import cart_total
from shop.report import rows


def main(argv=None):
    parser = argparse.ArgumentParser(prog="shop")
    parser.add_argument("order", help="JSON file: a list of [name, cents, quantity]")
    args = parser.parse_args(argv)
    with open(args.order) as fh:
        lines = json.load(fh)
    print("\n".join(rows(lines)))
    print(f"TOTAL {cart_total(lines) / 100:.2f}")


if __name__ == "__main__":
    main()
