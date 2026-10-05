# nexus-linux

Окно-заглушка на C++ и Qt 6. Оно не вызывает `nexus-core` и ничего не передаёт. На экране вкладки File transfer и Remote desktop, значки настроек и обновления, и пустые списки Nearby, Trusted и Log.

A C++ and Qt 6 placeholder window. It does not call `nexus-core` and transfers nothing. The screen has File transfer and Remote desktop tabs, settings and refresh icons, and empty Nearby, Trusted, and Log lists.

Нужны CMake и Qt 6 Widgets (`qt6-base-dev` в Debian и Ubuntu).

CMake and Qt 6 Widgets are required (`qt6-base-dev` on Debian and Ubuntu).

```bash
cd nexus-linux
cmake -S . -B build
cmake --build build
./build/Nexus
```
