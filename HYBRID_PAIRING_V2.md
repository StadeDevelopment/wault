# Deneysel Wault hibrit eşleştirme v2

Bu dal, önceden güvenilir bir kanaldan edinilmiş iki Ed25519 cihaz anahtarını gerektiren bir prototip sunar. Rollere göre sıralanmış cihaz anahtarları, iki nonce, iki ephemeral X25519 ve ML-KEM açık anahtarı, iki ratchet ML-KEM anahtarı ve yönsel KEM şifreli metinleri imza ve son transcript'e bağlanır. X25519 çıktısı ve iki ML-KEM katkısı, v2'ye ayrılmış anahtar türetimi için zorunludur. Ratchet ancak eşin yönsel anahtar doğrulamasından sonra açılır.

Ürün giriş noktası ve kalıcı eş kaydı henüz bağlanmadı. Ürün bağlantısı için ayrı v2 wire öneki, kısa süreli eşleştirme daveti, kullanıcının iki cihazı doğrulaması, kimlik ve KEM kayıtlarının atomik kasaya yazımı, eski snapshot'tan ayrılmış v2 oturum anahtarları ve kesinti testleri gerekir. Prototip DEK aktarım ilkelini eş doğrulaması ve nesil bağlı AEAD ile sınar. Gerçek kasa aktarımından önce ürün akışında yerel kullanıcı onayı ve karşılıklı doğrulama birlikte zorunludur. V1 ile otomatik anlaşma veya v1 üzerinden yeni DEK aktarımı kabul edilemez. Mevcut cihaz kimlikleri ve kasa verileri olduğu yerde kalır. Eski eşler yeni v2 oturumu açmadan önce iki tarafta güncellenir ve açıkça yeniden eşleştirilir.

Prototip dağıtıma hazır değildir. Ürün hâlâ mevcut v1 uygulamasını kullanır.
