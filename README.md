# Inventaris Kelas

Web app inventaris per lantai SMK Mitra Industri 02.

- `index.html`: aplikasinya (GitHub Pages)
- `schema.sql`: database, dijalankan di Supabase SQL Editor
- `Code.gs`: Apps Script yang menulis spreadsheet, satu sheet per lantai

Key di dalam file adalah publishable key Supabase. Tabelnya dikunci RLS, data cuma bisa dibuka lewat login.
