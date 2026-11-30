#!/usr/bin/env bash
cd "$(dirname "$0")" || exit 1
streamlit run UI/dashboard.py
