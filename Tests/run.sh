#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
python3 -B Tests/test_mail.py
swiftc Sources/{BuyerProfile,InvoiceReader,Mail,Stock}.swift Tests/LocalTests.swift -o .build/local-checks
.build/local-checks
