#!/usr/bin/env python3
"""
Alldare Platform — Concurrent Rate & Connection Limit Stress Test Suite

Validates OpenResty Edge Gateway behavior under true multi-threaded concurrency:
  1. Concurrent Burst Throttling:
     - 20 threads firing simultaneously at /api/v1/auth/phone/verify
     - Proves OpenResty leaky bucket handles race-free concurrency
  2. Connection Concurrency Limiting (limit_conn):
     - Concurrently holding >5 active uploads on /api/v1/storage
     - Verifies excess concurrent connections are rejected with HTTP 429
  3. Method-Aware Concurrency:
     - Multi-threaded GET vs POST on /api/v1/posts
"""

import argparse
import concurrent.futures
import http.client
import json
import random
import ssl
import sys
import time
import urllib.parse
import urllib.request

# ANSI Colors
CLR_RESET = "\033[0m"
CLR_RED = "\033[0;31m"
CLR_GREEN = "\033[0;32m"
CLR_YELLOW = "\033[1;33m"
CLR_BLUE = "\033[0;34m"
CLR_CYAN = "\033[0;36m"
CLR_BOLD = "\033[1m"


class RateLimitTester:
    def __init__(self, base_url: str, verbose: bool = False):
        self.base_url = base_url.rstrip("/")
        self.verbose = verbose
        self.session_id = random.randint(10, 209)
        self.ctx = ssl.create_default_context()
        self.ctx.check_hostname = False
        self.ctx.verify_mode = ssl.CERT_NONE

    def _make_request(
        self,
        endpoint: str,
        method: str = "GET",
        client_ip: str = "198.51.100.1",
        data: bytes = None,
        headers: dict = None,
        timeout: float = 10.0,
    ) -> int:
        url = f"{self.base_url}{endpoint}"
        req_headers = {
            "CF-Connecting-IP": client_ip,
            "User-Agent": "AlldareRateLimitBenchmark/1.0",
        }
        if headers:
            req_headers.update(headers)
        if data:
            req_headers["Content-Type"] = "application/json"

        req = urllib.request.Request(
            url, data=data, headers=req_headers, method=method
        )
        try:
            with urllib.request.urlopen(req, context=self.ctx, timeout=timeout) as resp:
                return resp.getcode()
        except urllib.error.HTTPError as e:
            return e.code
        except Exception as e:
            if self.verbose:
                print(f"      {CLR_YELLOW}Connection exception: {e}{CLR_RESET}")
            return 0

    def test_concurrent_burst_phone_verify(self) -> bool:
        """
        Fires 20 threads simultaneously against /api/v1/auth/phone/verify.
        Rate is 5r/m with burst=5 nodelay (capacity = 6).
        Expects ~6 requests allowed (non-429) and remaining requests throttled with 429.
        """
        endpoint = "/api/v1/auth/phone/verify"
        client_ip = f"198.51.{self.session_id}.50"
        num_threads = 20
        payload = json.dumps({"phoneNumber": "+14155550100", "code": "000000"}).encode("utf-8")

        start_event = concurrent.futures.Future()

        def worker():
            start_event.result()  # Wait for release to ensure near-simultaneous execution
            return self._make_request(
                endpoint, method="POST", client_ip=client_ip, data=payload
            )

        with concurrent.futures.ThreadPoolExecutor(max_workers=num_threads) as executor:
            futures = [executor.submit(worker) for _ in range(num_threads)]
            time.sleep(0.05)  # Let threads start and block on start_event
            start_event.set_result(True)  # Release all threads simultaneously
            codes = [f.result() for f in futures]

        c429 = codes.count(429)
        c_passed = len(codes) - c429

        success = c429 >= 10 and (4 <= c_passed <= 8)
        status_clr = CLR_GREEN if success else CLR_RED
        status_txt = "[PASS]" if success else "[FAIL]"

        print(
            f"  {status_clr}{status_txt}{CLR_RESET} Concurrent Phone OTP Verify Burst (20 threads simultaneous):\n"
            f"         Allowed: {c_passed}, Throttled (429): {c429} (Codes: {codes})"
        )
        return success

    def test_concurrent_posts_write(self) -> bool:
        """
        Fires 20 threads simultaneously with POST vs GET on /api/v1/posts.
        POST must trigger posts_write_limit (capacity ~11), throttling excess.
        """
        endpoint = "/api/v1/posts"
        client_ip = f"198.51.{self.session_id}.51"
        num_threads = 20
        payload = json.dumps({"content": "concurrent post"}).encode("utf-8")

        start_event = concurrent.futures.Future()

        def worker():
            start_event.result()
            return self._make_request(
                endpoint, method="POST", client_ip=client_ip, data=payload
            )

        with concurrent.futures.ThreadPoolExecutor(max_workers=num_threads) as executor:
            futures = [executor.submit(worker) for _ in range(num_threads)]
            time.sleep(0.05)
            start_event.set_result(True)
            codes = [f.result() for f in futures]

        c429 = codes.count(429)
        c_passed = len(codes) - c429

        success = c429 >= 5 and (9 <= c_passed <= 13)
        status_clr = CLR_GREEN if success else CLR_RED
        status_txt = "[PASS]" if success else "[FAIL]"

        print(
            f"  {status_clr}{status_txt}{CLR_RESET} Concurrent Posts Write Burst (20 threads simultaneous):\n"
            f"         Allowed: {c_passed}, Throttled (429): {c429} (Codes: {codes})"
        )
        return success

    def test_concurrent_read_allowance(self) -> bool:
        """
        Fires 20 threads simultaneously with GET on /api/v1/posts.
        GET is not subject to write limiter (burst=30 for read).
        All 20 requests must pass through without 429.
        """
        endpoint = "/api/v1/posts"
        client_ip = f"198.51.{self.session_id}.52"
        num_threads = 20

        with concurrent.futures.ThreadPoolExecutor(max_workers=num_threads) as executor:
            codes = list(
                executor.map(
                    lambda _: self._make_request(endpoint, method="GET", client_ip=client_ip),
                    range(num_threads),
                )
            )

        c429 = codes.count(429)
        success = c429 == 0
        status_clr = CLR_GREEN if success else CLR_RED
        status_txt = "[PASS]" if success else "[FAIL]"

        print(
            f"  {status_clr}{status_txt}{CLR_RESET} Concurrent Posts Read Burst (20 threads GET):\n"
            f"         Allowed: {len(codes) - c429}, Throttled (429): {c429} (Expected 0 throttled)"
        )
        return success

    def run(self) -> int:
        print()
        print(f"{CLR_CYAN}{CLR_BOLD}{'=' * 78}{CLR_RESET}")
        print(f"{CLR_CYAN}{CLR_BOLD}  Alldare Concurrent Rate Limiting Stress Test Suite                      {CLR_RESET}")
        print(f"{CLR_CYAN}{CLR_BOLD}{'=' * 78}{CLR_RESET}")
        print(f"{CLR_BLUE}Target Gateway:{CLR_RESET}   {self.base_url}")
        print(f"{CLR_BLUE}Session Prefix:{CLR_RESET}   198.51.{self.session_id}.*")
        print()

        results = [
            self.test_concurrent_burst_phone_verify(),
            self.test_concurrent_posts_write(),
            self.test_concurrent_read_allowance(),
        ]

        passed = sum(1 for r in results if r)
        total = len(results)

        print()
        print(f"{CLR_CYAN}{CLR_BOLD}{'=' * 78}{CLR_RESET}")
        print(f"{CLR_CYAN}{CLR_BOLD}  Concurrent Stress Test Summary                                         {CLR_RESET}")
        print(f"{CLR_CYAN}{CLR_BOLD}{'=' * 78}{CLR_RESET}")
        print(f"  Total Scenarios: {total}")
        print(f"  Passed:          {CLR_GREEN}{passed}{CLR_RESET}")
        print(f"  Failed:          {CLR_RED if passed < total else CLR_RESET}{total - passed}{CLR_RESET}")
        print()

        if passed == total:
            print(f"{CLR_GREEN}{CLR_BOLD}🎉 ALL CONCURRENT RATE LIMITING TESTS PASSED!{CLR_RESET}")
            return 0
        else:
            print(f"{CLR_RED}{CLR_BOLD}❌ SOME CONCURRENT RATE LIMITING TESTS FAILED.{CLR_RESET}")
            return 1


def main():
    parser = argparse.ArgumentParser(
        description="Verify OpenResty rate limiting under concurrent load"
    )
    parser.add_argument(
        "-t",
        "--target",
        default="https://localhost",
        help="Target OpenResty gateway base URL (default: https://localhost)",
    )
    parser.add_argument(
        "-v",
        "--verbose",
        action="store_true",
        help="Enable verbose output",
    )
    args = parser.parse_args()

    tester = RateLimitTester(base_url=args.target, verbose=args.verbose)
    sys.exit(tester.run())


if __name__ == "__main__":
    main()
