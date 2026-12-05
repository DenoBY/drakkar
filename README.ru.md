<p align="center"><img src="assets/logo.svg" width="112" height="112" alt=""></p>

<h1 align="center">Drakkar</h1>

<p align="center">Нативная ADE (Agentic Development Environment) для macOS — с настоящим терминалом на движке Ghostty.</p>

<p align="center"><a href="https://drakkar.run/ru/">Сайт</a> · <a href="https://drakkar.run/ru/docs/">Документация</a> · <a href="https://drakkar.run/ru/download/">Скачать</a></p>

<p align="center"><a href="https://github.com/DenoBY/drakkar/actions/workflows/ci.yml?query=branch%3Adevelop"><img src="https://github.com/DenoBY/drakkar/actions/workflows/ci.yml/badge.svg?branch=develop" alt="CI"></a> <a href="https://drakkar.run/ru/releases/"><img src="https://img.shields.io/github/v/tag/DenoBY/drakkar?sort=semver&amp;label=version" alt="Version"></a> <a href="https://drakkar.run/ru/download/"><img src="https://img.shields.io/badge/macOS-26%2B-blue?logo=apple" alt="macOS 26+"></a></p>

<p align="center"><sub><a href="README.md">English</a> · <b>Русский</b></sub></p>

<p align="center"><img src="assets/screenshot.png" width="880" alt="Drakkar: четыре агента, каждый в своём воркспейсе; один ждёт подтверждения правки, рядом shell гоняет тесты"></p>

Запускайте несколько агентов одновременно, каждого в своём git worktree и своей ветке, на вашем Mac или на ваших
Linux-серверах. Сразу видно, кому нужны вы; правки агента проверяются, как пул-реквест, а merge — когда всё устраивает.

## Что внутри

- **Воркспейсы**: у каждого агента свой git worktree и ветка, поэтому агенты не затирают работу друг друга.
- **Review**: весь дифф агента в одном месте; замечания к строкам уходят ему одним сообщением; потом merge или push.
- **Терминал**: вкладки и панели на libghostty, у каждого агента — состояние, модель и лимиты.
- **Sessions**: любую сессию агента в проекте можно прочитать, продолжить или ответвить.
- **Git**: лог, ветки и подробности коммита прямо под терминалами.
- **Файлы и редактор**: дерево в цветах git, редактор с language servers, поиск по файлам.
- **Backlog**: задачи для агентов в Markdown; отдайте задачу воркспейсу и смотрите, кто над ней работает.
- **Automations**: агенты по расписанию; их отчёты и вопросы ждут в Inbox.
- **Серверы**: проекты на ваших Linux-машинах по ssh; агенты работают, даже когда Mac спит.
- **Инструменты для агентов**: агенты в Drakkar сами открывают и вливают воркспейсы, ведут Backlog, настраивают автоматизации, подключения и Flows.

Сейчас Drakkar работает с Claude Code. Следующие — OpenCode и Codex. Планируем приложение для iPhone и iPad, чтобы
следить за агентами с телефона.

## Установка

Скачайте Drakkar с [drakkar.run](https://drakkar.run/ru/download/). Нужны macOS 26 или новее и Claude Code с вашим
входом — по подписке или с API-ключом. Сборки публикуются на drakkar.run; в GitHub Releases — только описание версий.

Или через [Homebrew](https://brew.sh):

```sh
brew install --cask denoby/tap/drakkar
```

## Сборка из исходников

Нужны Mac на Apple silicon с macOS 26, Xcode 26 или новее с Metal Toolchain и git. Docker — по желанию: он собирает
`drakkar-host` для серверов, а без него скрипт соберёт приложение без серверов.

```sh
xcodebuild -downloadComponent MetalToolchain
git clone https://github.com/DenoBY/drakkar.git && cd drakkar
Scripts/package_app.sh
open build/Drakkar.app
```

Первая команда нужна один раз.

Первая сборка идёт долго: скрипт скачивает нужную версию Zig и собирает библиотеку терминала Ghostty. Сборка из
исходников — со всеми функциями и без ключа; сама она не обновляется, обновляйте её `git pull` и тем же скриптом.
Подробнее — [Сборка из исходников](https://drakkar.run/ru/docs/build-from-source/).

## Участие

Как собрать и запустить Drakkar Dev, проверить правку и прислать pull request — [CONTRIBUTING.md](CONTRIBUTING.md)
(по-английски).

## Лицензия

[FSL-1.1-ALv2](LICENSE): можно использовать, менять и собирать самому, нельзя продавать на этом коде конкурирующий
продукт. Через два года после выхода каждая версия переходит на Apache 2.0. Лицензии сторонних библиотек — в
[`Licenses/`](Licenses/).

## Обратная связь

Вопросы и идеи — [GitHub Discussions](https://github.com/DenoBY/drakkar/discussions), ошибки —
[Issues](https://github.com/DenoBY/drakkar/issues), остальное — [support@drakkar.run](mailto:support@drakkar.run).
