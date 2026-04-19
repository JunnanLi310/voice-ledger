"""Frankfurter 汇率 API 客户端（https://www.frankfurter.app/）。"""
from __future__ import annotations

import math

import httpx


class FXClientError(Exception):
    pass


class FrankfurterClient:
    BASE_URL = "https://api.frankfurter.app"

    def __init__(self, transport: httpx.BaseTransport | None = None, timeout: float = 10.0) -> None:
        # follow_redirects: api.frankfurter.app 301 → api.frankfurter.dev/v1
        self._client = httpx.Client(transport=transport, timeout=timeout, follow_redirects=True)

    def close(self) -> None:
        self._client.close()

    def __enter__(self) -> "FrankfurterClient":
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()

    def fetch_latest(self, base: str, quotes: list[str]) -> dict[str, float]:
        """抓取一次最新汇率。

        返回：字典 {quote: rate}，rate 的语义是 "1 unit quote = rate unit base"。
        (Frankfurter 内部是 "1 base = X quote"，这里做了倒数转换。)
        """
        params = {"from": base, "to": ",".join(quotes)}
        try:
            resp = self._client.get(f"{self.BASE_URL}/latest", params=params)
        except httpx.HTTPError as e:
            raise FXClientError(f"network error: {e}") from e

        if resp.status_code >= 300:
            raise FXClientError(f"status {resp.status_code}: {resp.text[:200]}")

        body = resp.json()
        if "rates" not in body:
            raise FXClientError(f"missing 'rates' in body: {body}")

        rates: dict[str, float] = {}
        for q in quotes:
            v = body["rates"].get(q)
            if v is None:
                raise FXClientError(f"quote {q} missing from response: {body['rates']}")
            if not math.isfinite(v) or v <= 0:
                raise FXClientError(f"quote {q} has invalid rate {v}")
            rates[q] = 1.0 / float(v)
        return rates
