# Участие / Contributing

[Русский](#русский) · [English](#english)

## Русский

Nexus делает один автор. Спасибо, что заглянули.

### Ошибки и идеи

Пишите в [issues](https://github.com/Un1u6ky/nexus/issues/new/choose): там есть формы для ошибки и для предложения. Укажите оба устройства, их системы и версию Nexus: многое ломается только в одной паре, например Mac → Windows. Можно на русском или на английском.

Уязвимость не публикуйте в issue. Как сообщить о ней лично, написано в [SECURITY.md](SECURITY.md).

### Pull request

Сейчас pull request от сторонних участников не принимаются. Если хотите что-то изменить, сначала откройте issue и опишите, что и зачем. PR, отправленный без обсуждения, скорее всего будет закрыт, даже если он хороший.

### Форки

Форки приветствуются. Nexus распространяется по [GPL-3.0-or-later](LICENSE): свою версию можно менять и распространять, если она остаётся под той же лицензией с открытым исходным кодом.

Как собрать каждое приложение, написано в [README.md](README.md) и в README каждой системы: [macOS](nexus-macos/README.md), [Windows](nexus-windows/README.md), [iPhone](nexus-ios/README.md), [Android](nexus-android/README.md), [Linux](nexus-linux/README.md). Как устроен код и что где лежит: [AGENTS.md](AGENTS.md) и [nexus-core/docs/README.md](nexus-core/docs/README.md).

### Секреты релиза

Официальный релиз запускается из `.github/workflows/release.yml`. Секреты репозитория (Settings → Secrets and variables → Actions → Secrets) нужны только Release; CI и pull request их не получают:

- `NEXUS_UPDATE_SIGNING_KEY_BASE64` — base64 файла `~/.nexus-release/update-signing.key` (PKCS#8 Ed25519, открытая часть вшита в `nexus-update`). Храните офлайн-копию; без секрета релиз не подписывается и не публикуется.
- `NEXUS_ANDROID_KEYSTORE_BASE64` — base64 файла `~/.android/nexus-release.jks` (`base64 -i file | tr -d '\n'` на Mac, `base64 -w0 file` на Linux); `NEXUS_ANDROID_KEYSTORE_PASSWORD` — пароль хранилища; необязательные `NEXUS_ANDROID_KEY_ALIAS` (по умолчанию `nexus-release`) и `NEXUS_ANDROID_KEY_PASSWORD` (по умолчанию пароль хранилища). Без ключа официальный релиз не собирается: APK из обычного CI без секретов не подписан и не ставится обновлением поверх установленного.
- `NEXUS_MACOS_CERTIFICATE_BASE64` — base64 `.p12` с сертификатом и закрытым ключом «Nexus Release» (экспортируйте из связки ключей); `NEXUS_MACOS_CERTIFICATE_PASSWORD` — пароль `.p12`; необязательный `NEXUS_MACOS_SIGN_IDENTITY` (по умолчанию `Nexus Release`). Без сертификата официальный релиз не собирается, а обычная Mac-сборка в CI подписывается ad-hoc.

## English

Nexus is made by one author. Thanks for stopping by.

### Bugs and ideas

Open an [issue](https://github.com/Un1u6ky/nexus/issues/new/choose): there are forms for a bug and for a request. Name both devices, their systems, and the Nexus version: much breaks only in one pair, such as Mac → Windows. Russian or English is fine.

Do not post a vulnerability in an issue. How to report it privately is in [SECURITY.md](SECURITY.md).

### Pull requests

Pull requests from outside contributors are not accepted for now. If you want to change something, open an issue first and say what and why. A PR sent without that talk will most likely be closed, even a good one.

### Forks

Forks are welcome. Nexus is licensed under [GPL-3.0-or-later](LICENSE): you may change and share your own version as long as it stays under the same license with its source open.

How to build each app is in [README.md](README.md) and in each system's README: [macOS](nexus-macos/README.md), [Windows](nexus-windows/README.md), [iPhone](nexus-ios/README.md), [Android](nexus-android/README.md), [Linux](nexus-linux/README.md). How the code is laid out and what lives where: [AGENTS.md](AGENTS.md) and [nexus-core/docs/README.md](nexus-core/docs/README.md).

### Release secrets

An official release is started from `.github/workflows/release.yml`. Repository secrets (Settings → Secrets and variables → Actions → Secrets) are required only for Release; CI and pull requests never receive them:

- `NEXUS_UPDATE_SIGNING_KEY_BASE64` — base64 of `~/.nexus-release/update-signing.key` (PKCS#8 Ed25519; its public half is built into `nexus-update`). Keep an offline copy; without this secret a release is not signed or published.
- `NEXUS_ANDROID_KEYSTORE_BASE64` — base64 of `~/.android/nexus-release.jks` (`base64 -i file | tr -d '\n'` on a Mac, `base64 -w0 file` on Linux); `NEXUS_ANDROID_KEYSTORE_PASSWORD` — the store password; optional `NEXUS_ANDROID_KEY_ALIAS` (default `nexus-release`) and `NEXUS_ANDROID_KEY_PASSWORD` (defaults to the store password). Without the key an official release is not built: the APK from ordinary CI without secrets is unsigned and cannot update an installed app.
- `NEXUS_MACOS_CERTIFICATE_BASE64` — base64 of a `.p12` with the "Nexus Release" certificate and private key (export it from the keychain); `NEXUS_MACOS_CERTIFICATE_PASSWORD` — the `.p12` password; optional `NEXUS_MACOS_SIGN_IDENTITY` (default `Nexus Release`). Without the certificate an official release is not built, while an ordinary Mac CI build is signed ad-hoc.
