# GEMINI.md — Süpürgeç Proje Rehberi

**Süpürgeç** (`com.eso.supurgec`), macOS 14+ (Apple Silicon) için sıfır harici bağımlılıkla geliştirilmiş yerel temizlik, optimizasyon, bakım, kökten uygulama kaldırıcı, AppleSMC fan hızı kontrolcüsü ve canlı donanım/menü çubuğu izleme uygulamasıdır.

---

## 1. Klasör Yapısı

```text
Supurgec/
├── Package.swift                 # SwiftPM tanımı (macOS 14+, sıfır 3. parti paket)
├── ROADMAP.md                    # Planlanan ve tamamlanan özelliklerin yol haritası
├── build.sh                      # Release derleme, .app paketleme ve ad-hoc codesign
├── install.sh                    # /Applications/Süpürgeç.app yerel kurulum betiği
├── package_release.sh            # Dağıtım için .dmg ve .zip üretimi (+ lsregister temizliği)
├── .github/workflows/release.yml # macOS CI doğrulama ve GitHub Release iş akışı
├── Resources/
│   ├── Info.plist                # Uygulama kimliği, sürüm ve otomasyon izin açıklamaları
│   └── AppIcon.icns              # Retina uygulama ikonu
├── scripts/
│   └── make_icon.swift           # iconutil gerektirmeden doğrudan ikili .icns üreteci
└── Sources/Supurgec/
    ├── SupurgecApp.swift         # Saf AppKit @main girişi, NSWindow, NSStatusItem ve NSPopover yönetimi
    ├── Services/                 # İş mantığı, sistem/çekirdek okumaları ve arka plan aktörleri
    │   ├── SystemMonitor.swift          # Mach CPU/çekirdek, VM RAM, Swap, APFS Disk, Ağ, Fan/Termal ve Hız Testi
    │   ├── FanThermalService.swift      # AppleSMC (80-bayt IOConnect) fan kontrolü + kalıcı FanDaemon (Unix soket) + IOHID/SMC sensör okuyucu
    │   ├── ResourceInspectorModel.swift # Sınırsız süreç/alt süreç (rusage), disk haritası ve nettop ağ motoru
    │   ├── JunkScanner.swift            # Güvenli sistem ve Application Support gizli önbellek tarayıcısı
    │   ├── UninstallerModel.swift       # Çoklu seçmeli, 28 noktalı sıfır kalıntılı kökten kaldırıcı
    │   ├── OptimizationModel.swift      # Delta CPU örnekleyici, LaunchAgents/Daemons ve yetim servis analizi
    │   ├── MaintenanceModel.swift       # RAM purge, DNS sıfırlama, Spotlight ve sistem bakım görevleri
    │   ├── SmartScanModel.swift         # Tek tuşla çöp + hız + optimizasyon orkestratörü
    │   ├── LaunchAtLoginService.swift   # SMAppService.mainApp oturum açılışında başlatma yöneticisi
    │   ├── MenuBarSettings.swift        # Sabit genişlikli üst bar görünüm tercihleri (CPU, °C, RAM, Ağ, Disk)
    │   ├── TrashService.swift           # Tam Disk Erişimi veya Finder AppleScript yedekli Çöp Kutusu servisi
    │   ├── FileUtils.swift              # Gerçek disk tahsis boyutu ve güvenli dosya işlemleri
    │   └── Shell.swift                  # Alt süreç çalıştırma, tek seferlik sudoers + SMC yardımcı kurulumu (codesign ile yeniden imzalama) ve daemon öncesi fan komut yolu
    └── UI/                       # SwiftUI ekranları ve ortak bileşenler
        ├── Theme.swift                  # NavModule rotaları, renk paletleri ve @ViewState tanımı
        ├── SharedComponents.swift       # GlassCard, HeroMedallion, OrbActionButton, RoundCheckbox
        ├── MainWindowView.swift         # Sol kenar çubuğu ve modül yönlendiricisi
        ├── ResourceMonitorViews.swift   # Uygulama içi Bellek, İşlemci, Disk ve Ağ Merkezleri
        ├── FanControlView.swift         # Macs Fan Control tarzı Fan Hızı Kontrol Stüdyosu ve Termal Sensör Merkezi
        ├── MenuBarMonitorView.swift     # Üst menü çubuğu açılır özet ve mini detay penceresi
        ├── SmartScanView.swift          # Akıllı Tarama arayüzü
        ├── SystemJunkView.swift         # Sistem Çöpü arayüzü
        ├── UninstallerView.swift        # Çoklu seçmeli Kaldırıcı arayüzü
        ├── OptimizationView.swift       # Başlangıç servisleri ve süreç yönetimi arayüzü
        ├── MaintenanceView.swift        # Bakım görevleri arayüzü
        └── SettingsView.swift           # Üst bar kişiselleştirme, izinler ve öz kaynak tüketim ekranı
```

---

## 2. Mimari Kararlar

- **Saf AppKit Giriş Noktası (`SupurgecMain` + `AppDelegate`):** SwiftUI `App` / `Settings` sahnesinin Spotlight açılışında boş gri ayar penceresi üretmesini önlemek için uygulama yaşam döngüsü doğrudan `NSApplication` + `AppDelegate` üzerinden yönetilir.
- **Hibrit Pencere & Arka Plan Modu:** Ana pencere kapatıldığında uygulama sonlanmaz; `NSWindow` bellekten serbest bırakılır ve `NSApp.setActivationPolicy(.accessory)` ile Dock ikonu gizlenip yalnızca üst menü çubuğunda ~`%0` CPU/GPU ile çalışmaya devam eder.
- **Sessiz Başlangıç (`SMAppService.mainApp`):** Oturum açılışında macOS'un gönderdiği `keyAELaunchedAsLogInItem` AppleEvent bayrağı (veya `--background`) yakalanarak ana pencere açılmadan doğrudan menü çubuğu modunda başlar.
- **Talep Üzerine (On-Demand) Derin Örnekleme:** Tam süreç ağacı (`FullProcessSampler`), uygulama bazlı canlı ağ trafiği (`NetworkProcessSampler`) ve klasör boyutu analizleri yalnızca ilgili ekran açıkken (`.task`) çalışır; ekran kapandığında otomatik iptal olur.
- **Güvenlik Öncelikli Temizlik ve Kaldırma:**
  - `JunkScanner`, o an çalışan uygulamaları algılayıp önbelleklerini varsayılan olarak korur; şifre/çerez/oturum verilerine asla dokunmaz.
  - `UninstallerModel`, uygulamaları Çöp Kutusu'nda bekletmeden kalıcı siler, silmeden önce `lsregister -u` ve sonrasında `lsregister -gc` + `backgroundtaskmanagementd` yenilemesi çalıştırarak *Oturum Açma Öğeleri*'nde hayalet kayıt kalmasını engeller.
- **AppleSMC Fan Hızı Kontrolü ve Canlı Termal İzleme (`FanThermalService`):**
  - 80-bayt hizalı `SMCKeyData_t` (`IOConnectCallStructMethod`) ve `IOHIDEventSystemClient` üzerinden CPU performans/verimlilik çekirdekleri (`Tp*`, `Te*`), GPU grafik kümeleri (`Tg*`), SoC/Bellek (`TCMb`, `TVD0`, `TVmS`), NVMe SSD (`TH0A`, `TH0B`, `NAND`) ve Batarya (`TB0T`, `TB1T`, `TB2T`) sıcaklıklarını gerçek zamanlı okur.
  - Apple Silicon'da `thermalmonitord` sistem kilidini aşmak için `Stats.app` (`smc`) ile aynı `Ftst`/`F0Md`/`F0Tg` protokolünü (`v7`) uygular. Kilit açma el sıkışması: fan manuel modda değilse önce doğrudan `F0Md = 1` denenir; reddedilirse (`0x84`) `Ftst = 1` yazılır ve `F0Md = 1` kabul edilene kadar **300x100ms** (30 sn) yeniden denenir (~3-6 sn sürer, `thermalmonitord` bu sürede bırakır). Kilit açıldıktan sonra hedef devir (`F0Tg`) tek `IOConnectCallStructMethod` ile ~1 ms'de yazılır (seri geçiş).
  - **Kalıcı Daemon (`FanDaemon`, `--serve`):** Yardımcı, SMC bağlantısını **bir kez** açıp `/tmp/supurgec-fan.sock` Unix soketinden komut dinler (`ping`/`auto`/`unlock`/`set <fan> <rpm>`/`setall <oran>`). Uygulama her değişiklikte ayrı `sudo + ping + süreç` kurmak yerine bu sokete yazar; daemon yoksa `sudo -n helper --serve` ile arka planda başlatılır (soket yanıt vermezse eski süreç yoluna düşer).
  - **Ön-Kilit Açma (Pre-Unlock):** Fan paneli açılır açılmaz (`FanControlView.onAppear` → `prepareFanControl()` → `Shell.preunlockFanControl()`) kilit arka planda `--smc-fan unlock` ile önceden çözülür; böylece kullanıcı "Tam Güç" gibi bir hedef seçtiğinde geçiş anında olur (Stats gibi). Kilit açıldığında fan manuel modda **minimum devire** (`F0Mn`) sabitlenir; hedef yazılana kadar güvenli bekler.
  - **Bloke Etmeyen Arayüz:** `isApplyingFanControl` spinner'ı kaldırıldı; kaydırıcı sürüklenirken ~140ms debounce ile canlı uygulanır, bırakınca son değer anında yazılır. CPU 98°C üstüne çıkarsa güvenlik için otomatik moda geri döner.
  - **Yardımcı Kurulumu ve İmza:** Tek seferlik `/usr/local/libexec/supurgec-smc-helper` (`sudoers.d/supurgec`) kurulumu şifresiz çalışır. `.app` paketinden çıkarılan binary'nin imzası bozulduğundan (Apple Silicon'da `Killed: 9`), kurulum betiği kopyalamadan sonra **`codesign --force --sign -`** ile yeniden imzalar.

---

## 3. Kullanılan Kütüphaneler ve Sistem Araçları

- **Harici Bağımlılık:** Yok (`0` üçüncü parti kütüphane).
- **Apple Yerel Çerçeveleri:** `SwiftUI`, `AppKit`, `Combine`, `ServiceManagement`, `Carbon`, `CoreServices`, `IOKit`, `Foundation`, `Darwin`.
- **Çekirdek / Mach & BSD Çağrıları:** `host_statistics` / `host_processor_info` (genel ve çekirdek bazlı CPU), `host_statistics64` (VM bellek kırılımı), `sysctlbyname` (`vm.swapusage`, CPU mimarisi), `proc_pid_rusage` (`RUSAGE_INFO_V4` fiziksel bellek ayak izi ve disk G/Ç), `getifaddrs` (ağ arayüz sayaçları), `IOConnectCallStructMethod` (`AppleSMC` fan ve termal anahtarları), `IOHIDEventSystemClient` (PMU sıcaklık sensörleri).
- **macOS Yerleşik Araçları:** `/usr/bin/networkQuality` (hız ve RPM bufferbloat testi), `/usr/bin/nettop` (uygulama bazlı canlı ağ trafiği), `lsregister`, `purge`, `dscacheutil`, `tmutil`.

---

## 4. Kodlama ve Dağıtım Kuralları

1. **`@State` Yerine `@ViewState` Zorunluluğu:** CommandLineTools ortamında `SwiftUIMacros` eklentisi bulunmadığından SwiftUI görünümlerinde `@State` makrosu **kullanılmaz**; her zaman `Theme.swift` içinde tanımlı `@ViewState` (`typealias ViewState<Value> = SwiftUI.State<Value>`) kullanılır.
2. **Sıkı Eşzamanlılık ve Tip Denetimi:** Arka plan `actor` yapılarından `NSImage` gibi `Sendable` olmayan AppKit tipleri döndürülmez; dosya/paket yolu (`String`) döndürülüp ikonlar `@MainActor` üzerinde önbelleklenerek çözülür. Karmaşık aritmetik ifadeler CI (Xcode 16 Swift derleyicisi) uyumu için alt değişkenlere bölünür.
3. **Boşta Sıfır GPU Tüketimi:** `repeatForever` animasyonları yalnızca aktif bir tarama/işlem sürerken (`isBusy == true`) çalıştırılır, boşta durdurulur; saydamlık azaltma (`accessibilityReduceTransparency`) ayarına her kartta uyulur.
4. **Derleme ve Paketleme:** Derleme `./build.sh` (`swift build --disable-sandbox -c release`) ile yapılır. Dağıtım sonrası geçici `.dmg`/`.app` dosyaları `build/` içinde bırakılmaz (Spotlight'ta çift kayıt oluşmaması için).
5. **Korunan Yedek ve Homebrew Kuralları:** `checkpoint-v0.1-temiz` etiketi ve `backup/v0.1-temiz` dalı temiz geri dönüş noktasıdır; **asla** üzerine yazılmaz. `skyeso/homebrew-tap` (`Casks/supurgec.rb`) güncellemelerinde eski `postflight` yerine Homebrew 5 `postflight_steps` (`run "/usr/bin/xattr", args: ["-cr", "{{appdir}}/Süpürgeç.app"]`) kullanılır ve her sürümde `version` numarası artırılır.
