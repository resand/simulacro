#!/bin/sh
# What a change must pass before it is merged: formatting, lint and tests. Usage: ./check.sh
set -e
cd "$(dirname "$0")"
swift format lint --strict -r Sources Tests TestApp Package.swift Injected/Reflect.swift
swift test
