import os
from pathlib import Path

from dotenv import load_dotenv

BACKEND_DIR = Path(__file__).resolve().parent.parent
load_dotenv(BACKEND_DIR / ".env")

MSU_API_URL = os.getenv("MSU_API_URL", "https://test.merchantsafeunipay.com/msu/api/v2")
MSU_PAYMENT_PAGE = os.getenv("MSU_PAYMENT_PAGE", "https://test.merchantsafeunipay.com/merchant/payment/")
MSU_MERCHANT = os.getenv("MSU_MERCHANT", "")
MSU_MERCHANT_USER = os.getenv("MSU_MERCHANT_USER", "")
MSU_MERCHANT_PASSWORD = os.getenv("MSU_MERCHANT_PASSWORD", "")
MSU_SECRET_KEY = os.getenv("MSU_SECRET_KEY", "")
# 1 = lazni MSU (app/mock_msu.py), za razvoj bez Payten kredencijala
MSU_MOCK = os.getenv("MSU_MOCK", "") == "1"

PUBLIC_BASE_URL = os.getenv("PUBLIC_BASE_URL", "http://localhost:8000").rstrip("/")
DB_PATH = BACKEND_DIR / os.getenv("DB_PATH", "payments.db")
