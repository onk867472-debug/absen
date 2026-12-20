# ASN Digital Pro - Multi OPD (v3, siap GitHub Pages)

## Isi
index.html, manifest.webmanifest, sw.js, icon-192.png, icon-512.png, schema.sql, .nojekyll

## Langkah
1. Supabase > SQL Editor: jalankan seluruh isi schema.sql (aman diulang).
2. Authentication > Providers > Email: matikan "Confirm email" untuk pilot.
3. Isi SUPABASE_URL dan SUPABASE_KEY (anon key) di bagian atas script index.html. JANGAN memakai kunci service_role.
4. Unggah SEMUA file (kecuali schema.sql boleh tetap) ke root repositori GitHub.
5. GitHub > Settings > Pages > Branch main, folder / (root).
6. Supabase > Authentication > URL Configuration: isi Site URL dengan alamat Pages.
7. Daftar akun pertama di aplikasi, lalu di SQL Editor:
   update profiles set role='super_admin' where id=(select id from auth.users where email='EMAIL_ANDA');
8. Di HP: buka alamat https, menu browser > "Tambahkan ke layar utama".

Catatan: waktu memakai WITA; absen diproses server. Pencocokan wajah belum ada.
