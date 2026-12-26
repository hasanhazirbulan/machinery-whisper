# App Store Connect bilgileri · Machinery Whisper 1.0 (tr)

Paket kimliği: `com.hasanhazirbulan.MachineryWhisper` · Fiyat: Ücretsiz

| Alan | Değer |
|---|---|
| Ad (30) | Machinery Whisper |
| Alt başlık (30) | Fan sesini karşılaştır |
| Birincil kategori | Yardımcı Programlar |
| İkincil kategori | Yok |
| Telif hakkı | 2026 Hasan Hazırbulan |
| Destek URL’si | https://hasanhazirbulan.github.io/machinery-whisper-site/support.html |
| Gizlilik politikası URL’si | https://hasanhazirbulan.github.io/machinery-whisper-site/privacy.html |

## Tanıtım metni (170)
Fanının sesini üç kısa ölçümle referans al. Temizlik veya bakım sonrasında hangi frekans bantlarının değiştiğini gör.

## Açıklama
Machinery Whisper, bir fanın sesini kendi önceki ölçümleriyle karşılaştırır. Temizlikten, bakımdan veya parça değişiminden sonra sesin hangi bölümünün değiştiğini gösterir.

NASIL ÇALIŞIR
• Fanı, hız kademesini ve telefonun konumunu kaydet.
• Aynı koşullarda 10 saniyelik üç referans al.
• Yeni ölçümünü referansla karşılaştır ve en çok değişen frekans bantlarını gör.

ÖLÇÜMDE NELER VAR
• Canlı frekans spektrumu ve ses seviyesi
• Baskın frekans, spektral ağırlık merkezi, RMS ve tepe değerleri
• Referans ve yeni ölçümü birlikte gösteren grafik
• Her fan için ölçüm geçmişi
• Sessiz, kırpılmış veya kesintili ölçümleri reddeden kalite denetimi

GİZLİLİK
Ses cihazında işlenir ve kaydedilmez. Hesap, reklam ve izleme yoktur. Uygulama internete veri göndermez.

BİLMEN GEREKENLER
Machinery Whisper arıza teşhisi koymaz ve güvenlik kararı için kullanılmamalıdır. Sonuçlar telefonun konumundan, ortam gürültüsünden ve fan hızından etkilenir. dBFS değerleri kalibre edilmiş ses basıncı ölçümü değildir.

## Anahtar kelimeler (100)
fan,ses,spektrum,frekans,analiz,ölçüm,bakım,gürültü,fft,motor,desibel,teknisyen,atölye

## Uygulama gizliliği
**Veri toplanmıyor.** Ses yalnızca cihazda işlenir, profiller ve özetler cihazda kalır. Ağ kodu ve üçüncü taraf SDK yok.

## Yaş derecelendirmesi
Bütün içerik sorularına “Yok” / “Hayır”. Tıbbi bilgi, kullanıcı içeriği paylaşımı, web erişimi, mesajlaşma ve reklam yok.

## Dışa aktarma uyumluluğu
Şifreleme kullanılmıyor. `ITSAppUsesNonExemptEncryption = NO` pakette ayarlı.

## İnceleme notları (App Review)
Oturum açma gerekli: Hayır.

> Machinery Whisper compares the sound of a fan with earlier measurements of the same fan. The interface is in Turkish. No account or network connection is required.
>
> How to test on a device (any steady sound source works, such as a fan or a tone played from another device):
> 1. Tap “Fan ekle” (Add fan). Fill in the name, speed and phone position, then tap “Profili kaydet” (Save).
> 2. Open the profile and tap “Referans al · 10 sn” (Take reference), then “1. referansı al · 10 sn” (Take reference 1). Allow microphone access. Each measurement takes 10 seconds.
> 3. Repeat with the same button until 3 references are saved.
> 4. Tap “Ölçümü başlat · 10 sn” (Start measurement). The result shows the comparison with the references.
>
> A measurement is rejected if the sound is too quiet or is clipped. Audio is processed in memory on the device and is never recorded or transmitted. The app does not diagnose faults.

## TestFlight
**Beta açıklaması:** Bir fanın sesini üç referans ölçümle karşılaştıran uygulamanın ilk sürümü.

**Neler test edilmeli:** Ana sayfa, canlı ölçüm ve sonuç ekranları yenilendi. Aynı fanda üç referans ve bir karşılaştırma ölçümü alın. Ölçüm sırasında iptal, arka plana geçme, kulaklık takma ve mikrofon iznini reddetme durumlarını deneyin. Reddedilen ölçümlerde ekrandaki mesajı ve telefon modelini bildirin.
