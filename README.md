# smart-feeder

## Project structure

```
smart-feeder/
├── firmware/          # Основной ESP32-S3 (C++ / PlatformIO)
├── firmware_cam/      # Вторая плата ESP32-S3 с камерой (если будете шить её отдельно)
├── app/               # Мобильное приложение (Dart / Flutter)
├── docs/
│   ├── protocol.md    # Общие UUID характеристик BLE и JSON-поля
│   └── hardware.md    # Заметки сборщика и распиновка MCP23017
├── .gitignore
└── README.md
```
