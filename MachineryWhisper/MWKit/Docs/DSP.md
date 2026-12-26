# Akustik ölçüm ve karşılaştırma

## Veri akışı

AVAudioEngine ölçüm modunda dahili girişi doğrular. Analiz, donanımın örnekleme hızında, ilk kanalın Float32 PCM verisiyle çalışır. Faz farkı ve kanal iptali oluşmaması için kanallar karıştırılmaz. Her ölçüm, örnek sayısıyla sınırlandırılmış yaklaşık 10 saniyedir. Kaydedilen süre işlenen örnek sayısının örnekleme hızına bölümüdür.

Ses callback’i önceden ayrılmış 32.768 örneklik tampon belleğe kopyalar ve örnek zaman damgalarının sürekliliğini kontrol eder. Kısa kritik bölüm kopya ve sayaçlarla sınırlıdır. 10 ms zamanlayıcılı seri DSP kuyruğu her çevrimde en çok 4.096 örnek çeker. Arka planda işlem hızı giriş hızının altında kalırsa halkadaki yer aşılır ve ölçüm reddedilir. Boş tampon, devam etmeyen akış, zaman damgası boşluğu veya taşma geçerli ölçüm oluşturmaz. FFT kurulumu, pencere ve geçici diziler ölçüm süresince tekrar kullanılır. UI yaklaşık 16,7 Hz hızında, ham ses içermeyen bir anlık görüntü okur. İptalde motor ve zamanlayıcı durur ve örnekler kalıcı olarak saklanmaz.

Simülatör 48 kHz deterministik motor armoniklerini aynı pencerelere ve doğrulayıcıya gönderir. Test girdileri 440 Hz ve 1.000 Hz sinüs, sabit tohumlu geniş bant gürültü, sessizlik ve kırpılmış sinyal içerir. Üretim yolu yalnız gerçek mikrofonu kullanır.

## FFT ve bantlar

- Örnekleme hızı `fs`, pencere uzunluğu `N = 2048`, adım `H = 1024`. Tam pencereler işlenir, son kısmi pencere dışarıda kalır. Frekans çözünürlüğü `fs/N` olur. 44,1 kHz’de 21,53 Hz, 48 kHz’de 23,44 Hz.
- Önce pencerenin aritmetik ortalaması çıkarılır. Periyodik Hann `w[n] = 0,5 − 0,5 cos(2πn/N)`. Accelerate vDSP kompleks ileri FFT uygular. Çıktının DC bölmesi sıfırlanır.
- Tek taraflı güç `P[k] = c[k] · |X[k]|² / (N · Σw²)`. İç bölmelerde `c[k] = 2`, Nyquist’te `c[k] = 1`. Toplam güç, DC hariç pencere enerjisinin `Σw²` ile düzeltilmiş biçimidir. Birimi dijital tam ölçek genliğinin karesidir.
- 32 bandın sınırları `e[i] = 80 · (min(8000, fs/2) / 80)^(i/32)`. Her FFT bölmesinin temsil ettiği frekans aralığı, kestiği bantlara kesişim uzunluğuna göre bölüştürülür. Her bandın göreli gücü `band gücü / analiz aralığındaki toplam güç`. Canlı ve sonuç grafiklerinin dikey ekseni `10 log10(pay)`, −60 ile 0 dB arasıdır. Bu eksen göreli gücü gösterir.
- Baskın frekans, analiz aralığına giren gücü en yüksek bölmenin frekansıdır. Komşu bölmelerin log güçleriyle parabolik ara değerleme yapılır. Sonuç analiz aralığına sınırlandırılır. Bu değer tek başına dönme hızını vermez.
- Ağırlık merkezi `Σ(f[k] · P_aralık[k]) / ΣP_aralık[k]` ve birimi Hz’dir. Spektral düzlük, aralığa göre ağırlıklandırılmış geometrik güç ortalamasının aritmetik güç ortalamasına oranıdır. Log ve sıfıra bölme için güç tabanı `10⁻²⁴`.
- Pencere RMS değeri `sqrt(Σx²/N)`, tepe `max(|x|)`, tepe faktörü `tepe / RMS`. RMS ve tepe dBFS gösterimi `20 log10(max(genlik, 10⁻⁶))`. Genel ölçüm RMS ve tepe, örtüşen pencere değerlerinden bağımsız olarak her özgün örnek üzerinden hesaplanır. dBFS kalibre edilmiş ses basınç seviyesi değildir.
- Parmak izinde her özelliğin ve 32 güç payının pencereler boyunca ortancası ile ortanca mutlak sapması saklanır. Ortanca bant paylarının toplamının 1 olması gerekmez. Saklanan değerler sonradan yeniden normalize edilmez.

## Geçerlilik ve saklama

| Kontrol | Geçici eşik | Politika |
|---|---|---|
| Örnekleme hızı | Cihazda yalnız 44,1 ve 48 kHz, tap biçiminin hızı esas | v1, v2 |
| Sessiz pencere | RMS < −60 dBFS | v1, v2 |
| Aşırı sessizlik | Beklenen pencerelerin %20’sinden fazlası | v1, v2 |
| Kırpılma | En az bir örnekte mutlak genlik ≥ 0,999 | v1, v2 |
| Geçerli pencere | En az 8 pencere ve beklenen pencerelerin en az %80’i | v1, v2 |
| Eksik veya geçersiz veri | Tampon kaybı, NaN, sonsuz değer, hesaplanamayan spektral pencere, kesinti ve giriş değişiminde ret | v1, v2 |
| Süreksizlik | Zaman damgası boşluğu veya örtüşmesinde ret | v2 |
| Tekrar eden tampon | `maximumDuplicateBuffers` = 0 | v2 |
| Zaman damgası | En az bir geçiş doğrulanamazsa ret (`requiresVerifiedTimestamps`) | v2 |
| Biçim değişimi | Ölçüm sırasında örnekleme hızı veya kanal sayısı değişirse ret | v2 |

Bütün eşikler `MeasurementQualityValidator` içinde yapılandırılabilir. Gerçek cihazda kalibrasyon gerektiren geçici eşikler: sessizlik (−60 dBFS), aşırı sessizlik oranı (%20), geçerli pencere oranı (%80) ve sayısı (8), tekrar eden tampon sınırı (0) ve host-time toleransı (tampon süresinin yarısı, en az 1 ms). Kırpılma eşiği Float32 tam ölçek tanımından gelir. Bilinen PCM kaybı kabul edilmez. 2048 örnek pencere yakın tonları ayırma kapasitesini sınırlar. Fiziksel telefon konumundaki değişmeler akustik ölçümü etkiler.

SwiftData değişikliği mevcut `LevelMeasurement` modeline isteğe bağlı parmak izi alanı ekler. Mevcut mağaza ve uygulama kimliği korunur. Parmak izi, sürümlü bir JSON özeti olarak mevcut ölçüm satırıyla tek kayıtta yazılır. Kimlik UUID’dir. Fan profili ilişkisi mevcut SwiftData ilişkisiyle, makine adı ve kademe ise ölçüm anındaki değerlerle saklanır. Faz 1 seviyeleri ve ilerlemesi geçmişte görünür. Yalnız geçerli, bu derlemenin özellik ve FFT sürümüyle üretilmiş, aynı kaynaktaki ve aynı kademedeki spektral parmak izleri spektral referans sayısına girer. Eski simülatörün 8 kHz demo kayıtları görünür kalır ve yeni 48 kHz demo referanslarını engellemez.

## Karşılaştırma

`BandComparison`, ölçümden önce alınmış ve `FingerprintCompatibility` değeri aynı olan ilk üç referansı kullanır. Üç referans yoksa karşılaştırma üretmez. Her bandın referans değeri, üç referanstaki payın ortancasıdır. Fark, `(ölçüm payı − referans payı) × 100` olarak yüzde puanıdır. Mutlak farkı en az 0,05 puan olan en büyük üç bant gösterilir. Bu eşik yalnız gösterim içindir, istatistiksel anlamlılık sınırı değildir.

## Faz 2.1 · Güvenilirlik

### Zaman damgası bütünlüğü

Tap çağrısında `AVAudioTime` alanları bağımsız doğrulanır. `sampleTime` yalnız `isSampleTimeValid` doğruysa ve zaman çizelgesinin hızı PCM biçiminin hızına eşitse kullanılır. `hostTime` yalnız `isHostTimeValid` doğruysa ve sıfır değilse kullanılır. `StreamContinuityTracker` her tampon geçişini şu sırayla değerlendirir:

1. İki tamponun da `sampleTime` değeri varsa yeni başlangıç `önceki başlangıç + önceki uzunluk` olmalıdır. Büyükse boşluk sayılır ve aradaki örnekler kayıp sayılır. Küçükse örtüşme sayılır. Aynı başlangıç ve uzunluk tekrar eden tampondur.
2. Yoksa ve `hostTime` çapası varsa birikimli çerçeve muhasebesi uygulanır: `sapma = (hostTime − çapa) − çapadan beri kabul edilen örnek / fs`. `|sapma| ≤ max(1 ms, 0,5 × tampon süresi)` ise geçiş doğrulanır. Bu yedek yöntem en az yarım tamponluk kaybı yakalar, daha küçük boşlukları yakalayamaz.
3. İkisi de yoksa geçiş “doğrulanamadı” olarak işaretlenir. v2 politikası bunu reddeder (`timestampUnavailable`). Süreksizlik hiçbir durumda sessizce kabul edilmez.

Ölçümün bütünlük düzeyi en zayıf geçiştir (`sampleTime` > `hostTime` > `unverified`). Bu düzey kalite kaydında saklanır. Boşluk, örtüşme veya biçim değişiminden sonra halka yeni ses kabul etmez ve DSP kuyruğu bir sonraki adımda hatayı yayınlar. Boş tampon veya eksik kanal verisi kayıp tampon sayılır.

### Örnekleme hızı ve biçim

Analiz hızı `inputNode.outputFormat(forBus: 0)` hızıdır. Tap bu biçimle kurulur, örnekler yeniden etiketlenmez ve yeniden örnekleme yapılmaz. `AVAudioSession.sampleRate` farklıysa bu meşru kabul edilir, ölçüm tap hızıyla sürer ve fark tanılamada gösterilir. Desteklenen hızlar 44,1 ve 48 kHz’dir. Diğer hızlar `sampleRate`, Float32 olmayan veya çok kanallı iç içe biçimler `inputFormat` hatası verir. FFT kurulumu, pencere ve bant ağırlıkları her ölçümde gerçek hızdan yeniden oluşturulur. Ölçüm sırasında her tamponun hızı ve kanal sayısı denetlenir. Farklılık, `AVAudioEngineConfigurationChange` veya `routeConfigurationChange` ölçümü `formatChanged` ile durdurur. Profil, farklı hızdaki bir girişi `profileInput` ile reddeder.

### Sürümler ve tarihsel kalite

| Sürüm | Değer | Anlamı |
|---|---|---|
| Şema | 1 = Faz 2 (`spectrum-v1`), 2 = Faz 2.1 (`spectrum-v2`) | Parmak izi JSON yapısı |
| Özellik | 1 | Özellik çıkarım formülleri |
| FFT | 1 | N, H, pencere, bant sınırı formülü, normalizasyon |
| Kalite | 1 = Faz 2 eşikleri, 2 = 1 + akış bütünlüğü | `MeasurementQualityValidator.policy(version:)` |

Şema 2 parmak izi açık sürümleri ve `QualityDecision` kaydını (karar, kullanılan politikanın tam eşikleri) saklar. Şema 1 kayıtlarının sürümleri `AnalysisVersions.phase2` olarak çıkarılır. Okunan her parmak izi yalnız kendi kalite sürümünün kayıtlı politikasıyla yeniden denetlenir, güncel politikayla yeniden yorumlanmaz. Bu yalnız bozulma ve değiştirilme tespiti içindir. Kayıtlı politika dizindekiyle aynı değilse veya sürüm bilinmiyorsa kayıt geçmişte görünür kalır ama referans sayılmaz. Politika kayıtları hiçbir zaman düzenlenmez. Eşik değişikliği yeni bir sürüm gerektirir.

Karşılaştırılabilirlik: `FingerprintCompatibility`, yani özellik sürümü, FFT sürümü, tam `SpectrumConfiguration`, örnekleme hızı, giriş kimliği, kanal, demo/cihaz ve kademe birebir eşit olmalıdır. `FanProfile.comparableReferences(to:)` yalnız bu kümeyi döndürür. Gelecekte özellik veya FFT sürümü değişirse eski referanslar geçmişte kalır ve yeni bir referans serisi toplanır.

### Önbellek

`FingerprintCache`, çözülmüş ve tutarlılığı denetlenmiş parmak izlerini saklayan, saklanan JSON verisini anahtar olarak kullanan ve en çok 512 girdi tutan LRU önbelleğidir. Yük değişirse anahtar da değişir, bu yüzden güncellemeden sonra eski değer dönemez. Silinen satırların girdileri bir daha istenmez ve sınır aşılınca atılır. Satıra özgü alan denetimleri (sürüm etiketi, giriş, hız, kanal, demo) her erişimde yapılır. Başarısız çözümlemeler de önbelleğe alınır. Profil ekranı sayıları her çizimde bir kez hesaplar.

### Tanılama (yalnız DEBUG)

Ölçüm ekranında “Geliştirici tanılaması” bölümü şunları gösterir: işleme ve oturum örnekleme hızı, giriş biçimi, port türü, FFT yapılandırması, işlenen örnek, pencere sayıları, tampon, eksik, tekrar, süreksizlik ve kayıp sayıları, zaman damgası düzeyi ve geçiş sayıları, geçersiz sampleTime/hostTime sayısı, biçim değişimi, tap→DSP gecikmesi (ortalama/maks), en uzun DSP adımı, sonuç ve ret nedeni, sürümler. “Özeti kopyala” bu metni panoya koyar. Metin ham ses, port UID’si veya kişisel veri içermez.

## Bileşenler

| Bileşen | Dosya | Görev |
|---|---|---|
| `SpectrumConfiguration` | AcousticDSP.swift | N, H, analiz aralığı, 32 log bant sınırı, örnekleme hızı doğrulaması |
| `FFTProcessor` | AcousticDSP.swift | Ortalama çıkarma, Hann, vDSP FFT, tek taraflı güç. Tüm ara bellekler önceden ayrılır |
| `AcousticFeatureExtractor` | AcousticDSP.swift | Bölme→bant ağırlıkları bir kez hesaplanır. Baskın frekans, merkez, düzlük, tepe faktörü, bant payları |
| `MeasurementQualityValidator` | AcousticDSP.swift | Yapılandırılabilir eşiklerle kalite kararı |
| `AcousticFingerprint` / `SpectralAnalysis` | AcousticDSP.swift | Sürümlü, ham ses içermeyen ölçüm özeti |
| `PCMBuffer` | AudioProcessingService.swift | Sınırlı halka tampon, süreklilik kararı, kayıp/tekrar/biçim sayımı, gecikme |
| `StreamContinuityTracker`, `StreamReport`, `ProcessingFormat` | StreamIntegrity.swift | sampleTime/hostTime doğrulaması, bütünlük düzeyi, tap biçimi çözümlemesi |
| `AnalysisVersions`, `QualityDecision`, `FingerprintCompatibility` | AcousticDSP.swift | Sürüm yönetimi, saklanan kalite kararı, karşılaştırılabilirlik |
| `FingerprintCache` | FanProfile.swift | Sınırlı, içerik adresli çözümleme önbelleği |
| `MeasurementDiagnostics`, `DiagnosticsPanel` | StreamIntegrity.swift, DiagnosticsView.swift | DEBUG tanılaması ve kopyalanabilir özet |
| `SpectralAccumulator` | AudioProcessingService.swift | %50 örtüşmeli pencereleme, örnek düzeyinde seviye/kırpılma, ortanca/MAD toplama |
| `AudioProcessingService` | AudioProcessingService.swift | Seri DSP kuyruğu, kilitli anlık görüntü yayını, demo sinyal üretimi |
| `SpectrumView`, `SpectrumTrace` | SpectrumView.swift | Sonuç spektrumu ve kartlardaki küçük ses izi |
| `RecordingView`, `LiveDial` | SpectrumView.swift | Canlı kadran, kalan süre, dBFS, baskın frekans |
| `BandComparison`, `ReferenceComparisonCard` | MeasurementDetailView.swift | Üç referansla bant payı karşılaştırması ve sonuç kartı |
| `MeasurementDetailView` | MeasurementDetailView.swift | Sonuç ekranı, bilgi düğmeleri, gelişmiş ölçümler |

FFT yolu vDSP ile vektörleştirilmiştir: `vDSP_meanv`, `vDSP_vsadd`, `vDSP_vmul`, `vDSP_fft_zip`, `vDSP_zvmags`, `vDSP_vsmulD`. Parseval kontrolündeki enerji toplamları çift duyarlıkla (`vDSP_vspdp`, `vDSP_svesqD`) yapılır. Pencere kaydırma tek bir bellek kopyasıdır.

## Doğrulama

Swift Testing testleri; 44,1/48 kHz’de 440 Hz ve 1.000 Hz tonları (±0,15 bölme), motor harmoniklerinde temel frekans, iki tonlu ağırlık merkezi (±0,5 Hz), sinüs ve gürültüde Parseval eşitliği, DC hariç tutma, log bant eşlemesi ve Nyquist sınırı, gürültü ile ton düzlüğü, kare dalga ve sinüs tepe faktörü, NaN/sonsuz/negatif güç reddi, sessizlik, kırpılma, eksik tampon, kısmi son pencere, tampon sınırlarından bağımsız örtüşme, Faz 1 mağazasının geçişi, parmak izi kalıcılığı, bozuk veya uyumsuz parmak izinin referans sayılmaması ve demo/cihaz verisi ayrımını kapsar.

Uçtan uca demo testleri (`DemoPipelineTests`) üretimdeki yolu kısaltılmış 0,5 sn ölçümle çalıştırır: `DemoAudioSource` → `AudioProcessingService` seri kuyruğu → `SpectralAccumulator` → `MeasurementCapture` yoklaması → `FanProfile.makeSpectralMeasurement`. 440/1.000 Hz sinüs 22/22 geçerli pencere ve demo etiketli parmak izi üretir, gürültü kabul edilir, sessizlik reddedilir, kırpılma süre dolmadan reddedilir, profil girişi uyuşmazlığı kaynağı kapatır. Testlerde demo her DSP adımında sabit 2048 örnek üretir (`DemoPacing.samplesPerTick`) ve gözetim saati dondurulur (`WatchdogClock.frozen`). Bu yüzden sonuç zamanlamaya bağlı değildir ve iki çalıştırma birebir aynı analizi verir. Uygulamadaki simülatör demosu gerçek zamanlı ilerler.

Faz 2.1 testleri (`ReliabilityTests.swift`): sampleTime boşluk/örtüşme/tekrar sınıflaması, host-time yedeği ve toleransı, sampleTime kaybından sonra toparlanma, zaman damgası yokluğunda ret ve yapılandırılabilir gevşetme, `AVAudioTime` alanlarının bağımsız doğrulanması, halkanın süreksizlikten sonra durması, gecikme ölçümü, tap hızının oturum hızına üstünlüğü, desteklenmeyen biçimler, 44,1/48 kHz analiz, ölçüm ortasında biçim değişimi, belirlenimci gözetim saati, Faz 2 parmak izinin kendi politikasıyla değerlendirilmesi, saklanan kararın politika eşleşmesi, bilinmeyen sürümler, uyumsuz parmak izlerinin ayrılması, önbellek isabeti/LRU/güncelleme/silme ve 300 kayıtla performans ölçümü.

Önbellek ölçümü (simülatör, Debug, 300 kayıt × 5 çizim = 1.500 erişim): önbelleksiz yaklaşık 59 ms (erişim başına ~40 µs), önbelleği doldurma 14 ms, önbellekli 8 ms (erişim başına ~5 µs). Bu yaklaşık 7 kat iyileşmedir.

Simülatörde Debug derlemesinde 480.000 örneğin (48 kHz’de 10 sn) işlenmesi ve toplanması yaklaşık 0,19 sn sürdü. Bu, giriş hızının yaklaşık %2’sidir. Simülatörde tam 10 sn demo ölçümü 467/467 geçerli pencere, 220 Hz baskın frekans ve −15,3 dBFS RMS verdi. Canlı ekranda kadran, spektrum, kalan süre, dBFS, baskın frekans ve iptal düğmesi kaydırmadan görünür kaldı. Gerçek cihaz ve Release ölçümü yapılmadı.

`MicrophoneSource` içindeki `AVAudioEngine` tembel oluşturulur. SwiftUI, `@State` başlangıç değerini üst görünüm her yenilendiğinde yeniden hesaplar. Bu sayede atılan kaynak örnekleri ses motoru ayırmaz.

Sonuç ekranında spektral düzlük 0,001’in altındaysa `< 0,001` olarak gösterilir. Tonal sinyallerde değer 10⁻¹¹ mertebesine iner ve ondalık gösterim okunamaz. Kesin değer parmak izinde saklanır.

## Kalan sınırlamalar

- Gerçek iPhone’daki `sampleTime`/`hostTime` geçerliliği, tap tampon boyutu ve host-time sapması henüz ölçülmedi. Tanılama özeti bu ölçüm için eklendi.
- Host-time yedeği yarım tampondan küçük kayıpları yakalayamaz. Yalnız sampleTime doğrulaması örnek düzeyinde kesindir.
- Tekrar eden tampon sınırı 0’dır. Sistem gerçekten tekrar gönderiyorsa ölçümler reddedilir. Cihaz verisiyle gözden geçirilmelidir.
- Ölçüm bir kez başladığında biçim değişirse ölçüm durur. Yeniden kaynak ayırma bir sonraki ölçümde yapılır, ölçüm ortasında yapılmaz.
- Önbellek anahtarı JSON verisidir. Her erişimde veri karşılaştırılır (~5 µs). Binlerce kayıtta satır kimliğiyle anahtarlama düşünülebilir.
- Erişilebilirlik boyutlarında sabit alt çubuk `accessibility1` boyutunda büyümeyi bırakır. Etiketler uzun basışta büyük içerik görüntüleyicisinde tam boyutta görünür. Canlı satır dar alanda yalnız değerleri gösterir, VoiceOver etiketleri tamdır.
- `.measurement` modu sistem ses işlemesini azaltır ama mikrofon frekans tepkisi cihazlar arasında farklıdır. dBFS değerleri cihazlar arasında karşılaştırılamaz.

Uygulama karşılaştırma sunar ama anomali puanı, normal/arızalı kararı veya teşhis üretmez. Bunun için saha verisi gerekir.
