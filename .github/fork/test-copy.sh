#!/bin/bash
# Turns the checkout into a separate app that installs next to the real one and shows a Band 9 as
# its demo band. The bundle id stays the same for every branch, so a new build updates the last one.
set -euo pipefail
sed -i.bak 's/PRODUCT_BUNDLE_IDENTIFIER: dev\.cobanov\.freeband$/PRODUCT_BUNDLE_IDENTIFIER: dev.cobanov.freeband.b9test/; s/CFBundleDisplayName: .*/CFBundleDisplayName: Freeband B9 Test/' ios/project.yml
sed -i.bak 's/Band(name: "Xiaomi Smart Band 10 Pro", mac/Band(name: "Xiaomi Smart Band 9 C3D4", mac/' ios/Freeband/App/DemoData.swift
rm ios/project.yml.bak ios/Freeband/App/DemoData.swift.bak
git diff -U0
grep -q 'PRODUCT_BUNDLE_IDENTIFIER: dev.cobanov.freeband.b9test' ios/project.yml || { echo "The bundle id line in project.yml has changed"; exit 1; }
