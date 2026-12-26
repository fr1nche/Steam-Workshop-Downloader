# Публикация проекта на GitHub

## 1. Создание репозитория

1. Войдите в GitHub и нажмите **New repository**.
2. Укажите имя `SteamWorkshopDownloader`.
3. Выберите Public или Private.
4. Не добавляйте автоматически README, .gitignore или LICENSE — они уже есть в этом проекте.
5. Создайте пустой репозиторий.

## 2. Загрузка файлов через сайт GitHub

1. Откройте созданный репозиторий.
2. Нажмите **Add file → Upload files**.
3. Перетащите содержимое папки `SteamWorkshopDownloader` (включая скрытые `.github`, `.gitignore` и `.gitattributes`).
4. Нажмите **Commit changes**.

Либо используйте Git:

```bash
git init
git add .
git commit -m "Initial release: Steam Workshop Downloader v10.0"
git branch -M main
git remote add origin https://github.com/ВАШ_ЛОГИН/SteamWorkshopDownloader.git
git push -u origin main
```

## 3. Сборка EXE

После загрузки репозитория откройте вкладку **Actions** и запустите workflow **Build Windows EXE** через **Run workflow**. Готовый EXE появится в Artifacts.

## 4. Создание GitHub Release

Чтобы автоматически создать Release с EXE:

```bash
git tag v10.0.0
git push origin v10.0.0
```

GitHub Actions соберёт приложение и опубликует EXE в Releases.

## Важно

`BUILD.bat` создаёт EXE в корне проекта и не перемещает файлы исходного кода. Не загружайте готовый EXE в Git вручную — он исключён через `.gitignore`.
