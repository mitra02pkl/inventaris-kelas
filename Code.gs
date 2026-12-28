/**
 * INVENTARIS KELAS - penulis spreadsheet
 * Aplikasinya di github.io, datanya di Supabase. Skrip ini cuma narik data lalu nulis satu sheet per lantai.
 * Pertama kali: jalankan fungsi siapkan() dan izinkan aksesnya.
 */
const SUPABASE_URL = 'https://kxtslanisblpndmmaley.supabase.co';
const SUPABASE_KEY = 'sb_publishable_c7l_I0WsycXI85UEK05vyQ_YRz5MUsC'; // publishable key, memang boleh publik
const FONT = 'Arial';

function siapkan() {
  const ss = buku_();
  UrlFetchApp.fetch(SUPABASE_URL + '/rest/v1/rpc/inv_status', opsi_({}));
  Logger.log('Siap. Spreadsheet: ' + ss.getUrl());
}

function doGet() {
  return json_({ ok: true, app: 'Inventaris Kelas' });
}

function doPost(e) {
  try {
    const token = JSON.parse(e.postData.contents).token;
    const data = ambil_(token);
    const kunci = LockService.getScriptLock();
    if (!kunci.tryLock(25000)) return json_({ error: 'Spreadsheet lagi ditulis orang lain. Coba lagi sebentar.' });
    try {
      return json_({ url: tulis_(ambil_(token) || data) });
    } finally {
      kunci.releaseLock();
    }
  } catch (err) {
    return json_({ error: String(err.message || err) });
  }
}

function json_(o) {
  return ContentService.createTextOutput(JSON.stringify(o)).setMimeType(ContentService.MimeType.JSON);
}

function opsi_(body) {
  return {
    method: 'post', contentType: 'application/json', muteHttpExceptions: true,
    headers: { apikey: SUPABASE_KEY }, payload: JSON.stringify(body)
  };
}

function ambil_(token) {
  const r = UrlFetchApp.fetch(SUPABASE_URL + '/rest/v1/rpc/inv_data', opsi_({ p_token: String(token || '') }));
  const d = JSON.parse(r.getContentText());
  if (r.getResponseCode() !== 200) throw new Error(d.message || 'Supabase menolak permintaan.');
  return d;
}

function buku_() {
  const p = PropertiesService.getScriptProperties();
  const id = p.getProperty('SPREADSHEET_ID');
  if (id) return SpreadsheetApp.openById(id);
  const ss = SpreadsheetApp.create('Inventaris Kelas SMK Mitra Industri 02');
  p.setProperty('SPREADSHEET_ID', ss.getId());
  return ss;
}

// teks yang diawali = + - @ jangan sampai dibaca sebagai rumus
function teks_(s) {
  s = String(s == null ? '' : s);
  return /^[=+\-@']/.test(s) ? "'" + s : s;
}

function kondisi_(i) {
  if (i.baik + i.ringan + i.berat === 0) return '';
  if (!i.ringan && !i.berat) return 'Baik';
  if (!i.baik && !i.berat) return 'Rusak Ringan';
  if (!i.baik && !i.ringan) return 'Rusak Berat';
  const b = [];
  if (i.baik) b.push(i.baik + ' Baik');
  if (i.ringan) b.push(i.ringan + ' Rusak Ringan');
  if (i.berat) b.push(i.berat + ' Rusak Berat');
  return b.join(', ');
}

function tulis_(d) {
  const ss = buku_();
  const p = PropertiesService.getScriptProperties();
  const lama = JSON.parse(p.getProperty('SHEET_APP') || '[]');
  const jam = Utilities.formatDate(new Date(), 'Asia/Jakarta', 'dd/MM/yyyy HH:mm');
  const isi = {};
  d.isi.forEach(function (i) { isi[i.r + '|' + i.b] = i; });
  const nama = [];

  d.lantai.forEach(function (l) {
    const n = l.gedung + l.nomor;
    nama.push(n);
    tulisLantai_(sheet_(ss, n), n, d.ruangan.filter(function (r) { return r.lantai === l.id; }), d.barang, isi, jam);
  });
  nama.push('Rekap', 'Barang Rusak');
  tulisRekap_(sheet_(ss, 'Rekap'), d, jam);
  tulisRusak_(sheet_(ss, 'Barang Rusak'), d, jam);

  // cuma sheet buatan skrip ini yang dihapus; sheet tambahan bikinan sendiri aman
  lama.concat(['Sheet1', 'Sheet 1']).forEach(function (n) {
    const s = nama.indexOf(n) < 0 && ss.getSheetByName(n);
    if (s && (lama.indexOf(n) >= 0 || s.getLastRow() === 0)) ss.deleteSheet(s);
  });
  p.setProperty('SHEET_APP', JSON.stringify(nama));
  SpreadsheetApp.flush();
  return ss.getUrl();
}

function sheet_(ss, n) {
  return ss.getSheetByName(n) || ss.insertSheet(n, ss.getNumSheets());
}

function kosongkan_(s, baris, kolom) {
  s.setFrozenRows(0);
  s.setFrozenColumns(0);
  s.getRange(1, 1, s.getMaxRows(), s.getMaxColumns()).breakApart().clear();
  if (s.getMaxRows() < baris) s.insertRowsAfter(s.getMaxRows(), baris - s.getMaxRows());
  if (s.getMaxColumns() < kolom) s.insertColumnsAfter(s.getMaxColumns(), kolom - s.getMaxColumns());
}

function judul_(s, teks, jam, kolom) {
  s.getRange(1, 1, 1, kolom).merge().setValue(teks).setFontWeight('bold').setHorizontalAlignment('center');
  s.getRange(2, 1, 1, kolom).merge().setValue('Diperbarui otomatis ' + jam + ' WIB. Ubah datanya lewat aplikasi, ketikan di sheet ini akan tertimpa.')
    .setFontSize(8).setFontColor('#666666').setHorizontalAlignment('center').setWrap(true);
}

function tulisLantai_(s, n, ruangan, barang, isi, jam) {
  const pakai = barang.filter(function (b) {
    return b.standar || ruangan.some(function (r) { return isi[r.id + '|' + b.id]; });
  });
  const kolom = 2 + ruangan.length * 2;
  const baris = 4 + pakai.length;
  kosongkan_(s, baris, kolom);
  judul_(s, 'Data Inventaris Kelas Gedung ' + n, jam, kolom);

  const h1 = ['Kode', 'Barang'], h2 = ['', ''];
  ruangan.forEach(function (r) { h1.push(teks_(r.nama), ''); h2.push('Jumlah', 'Kondisi'); });
  const rows = [h1, h2].concat(pakai.map(function (b) {
    const row = [teks_(b.kode), teks_(b.nama)];
    ruangan.forEach(function (r) {
      const i = isi[r.id + '|' + b.id];
      row.push(i ? i.baik + i.ringan + i.berat : '', i ? kondisi_(i) : '');
    });
    return row;
  }));
  const area = s.getRange(3, 1, rows.length, kolom);
  area.setValues(rows).setFontFamily(FONT).setFontSize(10).setVerticalAlignment('middle')
    .setBorder(true, true, true, true, true, true, '#000000', SpreadsheetApp.BorderStyle.SOLID);
  s.getRange(3, 1, 2, kolom).setFontWeight('bold').setHorizontalAlignment('center');
  s.getRange(3, 1, 2, 1).merge();
  s.getRange(3, 2, 2, 1).merge();
  ruangan.forEach(function (r, k) { s.getRange(3, 3 + k * 2, 1, 2).merge(); });
  if (pakai.length && ruangan.length) s.getRange(5, 3, pakai.length, kolom - 2).setHorizontalAlignment('center').setWrap(true);
  s.setColumnWidth(1, 90).setColumnWidth(2, 190);
  if (ruangan.length) s.setColumnWidths(3, ruangan.length * 2, 90);
  s.setFrozenRows(4);
}

function tabel_(s, judul, jam, kepala, rows, lebar) {
  kosongkan_(s, 3 + Math.max(rows.length, 1), kepala.length);
  judul_(s, judul, jam, kepala.length);
  s.getRange(3, 1, rows.length + 1, kepala.length).setValues([kepala].concat(rows)).setFontFamily(FONT).setFontSize(10)
    .setBorder(true, true, true, true, true, true, '#000000', SpreadsheetApp.BorderStyle.SOLID);
  s.getRange(3, 1, 1, kepala.length).setFontWeight('bold').setHorizontalAlignment('center');
  lebar.forEach(function (w, i) { s.setColumnWidth(i + 1, w); });
  s.setFrozenRows(3);
}

function tulisRekap_(s, d, jam) {
  const rows = d.barang.map(function (b) {
    const t = [0, 0, 0];
    d.isi.forEach(function (i) { if (i.b === b.id) { t[0] += i.baik; t[1] += i.ringan; t[2] += i.berat; } });
    return [teks_(b.kode), teks_(b.nama), t[0], t[1], t[2], t[0] + t[1] + t[2]];
  });
  tabel_(s, 'Rekap Inventaris Kelas', jam, ['Kode', 'Barang', 'Baik', 'Rusak Ringan', 'Rusak Berat', 'Total'], rows, [90, 190, 80, 100, 100, 80]);
}

function tulisRusak_(s, d, jam) {
  const R = {}, B = {};
  d.ruangan.forEach(function (r) { R[r.id] = r; });
  d.barang.forEach(function (b) { B[b.id] = b; });
  const rows = d.isi.filter(function (i) { return i.ringan || i.berat; }).map(function (i) {
    return [teks_(R[i.r].nama), teks_(B[i.b].kode), teks_(B[i.b].nama), i.ringan, i.berat, teks_(i.catatan)];
  }).sort(function (a, b) { return String(a[0]).localeCompare(String(b[0])); });
  tabel_(s, 'Barang Rusak', jam, ['Ruangan', 'Kode', 'Barang', 'Rusak Ringan', 'Rusak Berat', 'Catatan'], rows, [90, 90, 190, 100, 100, 260]);
}
