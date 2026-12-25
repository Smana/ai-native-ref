import unittest

from shop.cart import cart_total
from shop.pricing import line_total


class Pricing(unittest.TestCase):
    def test_no_discount_below_ten(self):
        self.assertEqual(line_total(200, 9), 1800)

    def test_discount_starts_at_ten(self):
        self.assertEqual(line_total(200, 10), 1700)

    def test_cart(self):
        self.assertEqual(cart_total([("pen", 200, 1), ("cup", 500, 2)]), 1200)


if __name__ == "__main__":
    unittest.main()
