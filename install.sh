#!/usr/bin/env bash
# setup_hyde_and_pkgs.sh
# Вариант: НЕ устанавливает yay вручную. Ожидает, что HyDE установит yay в своём install.sh.
set -euo pipefail

TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
LOGFILE="${HOME}/setup_hyde_${TIMESTAMP}.log"
exec > >(tee -a "$LOGFILE") 2>&1

HYDE_GIT="https://github.com/HyDE-Project/HyDE"
HYDE_DIR="${HOME}/HyDE"
REQUESTED_HYDE_TAG="v2025.7.3"

# пакеты, которые пытаемся ставить pacman'ом в первую очередь
PACMAN_PKGS=(telegram-desktop obs-studio chromium discord signal-desktop impression lsd ncdu mixxx krita)
# пакеты AUR — будут устанавливаться через yay (если он появится)
AUR_PKGS=(figma-linux hiddify yandex-music)

log() { printf '%s %s\n' "$(date +'%Y-%m-%d %H:%M:%S')" "$*"; }
stage() { printf "\n==== %s ====\n" "$1"; log "$1"; }

failed_steps=()
installed_pkgs=()

install_with_pacman() {
  local pkg=$1
  log "pacman -> попытка установить: $pkg"
  if sudo pacman -S --needed --noconfirm "$pkg"; then
    installed_pkgs+=("$pkg")
    return 0
  else
    log "pacman не установил $pkg"
    return 1
  fi
}

install_with_yay() {
  local pkg=$1
  log "yay -> попытка установить: $pkg"
  if yay -S --noconfirm --needed "$pkg"; then
    installed_pkgs+=("$pkg")
    return 0
  else
    log "yay не установил $pkg"
    return 1
  fi
}

# --- 1) HyDE clone, checkout, run install.sh ---
stage "1) HyDE: clone, checkout ${REQUESTED_HYDE_TAG}, run install.sh"
log "Лог: $LOGFILE"

if [ -d "${HYDE_DIR}/.git" ]; then
  log "Папка ${HYDE_DIR} уже есть — делаю fetch..."
  ( cd "$HYDE_DIR" && git fetch --tags --prune ) || log "git fetch failed (продолжаю)"
else
  log "Клонирую HyDE в ${HYDE_DIR}..."
  rm -rf "${HYDE_DIR}" || true
  git clone "${HYDE_GIT}" "${HYDE_DIR}" || {
    log "Ошибка клонирования ${HYDE_GIT}"
    failed_steps+=("HyDE: git clone failed")
  }
fi

(
  cd "${HYDE_DIR}" || { log "Не могу зайти в ${HYDE_DIR}"; failed_steps+=("HyDE: cd failed"); }
  git remote set-url origin "${HYDE_GIT}" || true

  # попытка checkout запрошенного тега, затем фолбэки, затем latest tag, затем main/master
  if git rev-parse --verify --quiet "refs/tags/${REQUESTED_HYDE_TAG}" >/dev/null; then
    git checkout "${REQUESTED_HYDE_TAG}" && log "Checkout ${REQUESTED_HYDE_TAG} OK"
  else
    log "Тег ${REQUESTED_HYDE_TAG} не найден локально, делаю fetch --tags"
    git fetch --tags origin || log "git fetch --tags failed"
    if git rev-parse --verify --quiet "refs/tags/${REQUESTED_HYDE_TAG}" >/dev/null; then
      git checkout "${REQUESTED_HYDE_TAG}" && log "Checkout ${REQUESTED_HYDE_TAG} OK after fetch"
    else
      # latest tag fallback
      LATEST_TAG="$(git ls-remote --tags origin | awk -F/ '{print $NF}' | sed 's/\^{}//' | sort -V | tail -n1 || true)"
      if [ -n "$LATEST_TAG" ]; then
        log "Попытка checkout latest tag: ${LATEST_TAG}"
        git checkout "${LATEST_TAG}" || log "Не удалось checkout ${LATEST_TAG}"
      else
        log "Переключаюсь на main/master"
        git checkout main || git checkout master || log "Не удалось checkout main/master"
      fi
    fi
  fi

  # Запуск install.sh (если есть)
  if [ -x "Scripts/install.sh" ]; then
    log "Запускаю ${HYDE_DIR}/Scripts/install.sh ..."
    cd Scripts
    if ./install.sh; then
      log "HyDE install.sh завершён."
    else
      log "install.sh вернул ошибку."
      failed_steps+=("HyDE: install.sh failed")
    fi
  else
    log "install.sh не найден или не исполняемый в ${HYDE_DIR}/Scripts"
    failed_steps+=("HyDE: install.sh missing")
  fi
)

# --- 2) BlackArch strap ---
stage "2) Добавление BlackArch (strap.sh)"
tmp_strap="/tmp/blackarch_strap_${TIMESTAMP}.sh"
if curl -fsSL -o "${tmp_strap}" https://blackarch.org/strap.sh; then
  chmod +x "${tmp_strap}"
  if sudo "${tmp_strap}"; then
    log "BlackArch strap.sh выполнен успешно."
  else
    log "BlackArch strap.sh вернул ошибку."
    failed_steps+=("BlackArch: strap.sh failed")
  fi
  rm -f "${tmp_strap}"
else
  log "Не удалось скачать strap.sh"
  failed_steps+=("BlackArch: download strap.sh failed")
fi

# --- 3) Установка пакетов ---
stage "3) Установка пакетов: pacman + (AUR через yay если появился)"
log "Обновляю систему (pacman -Syu)"
sudo pacman -Syu --noconfirm || log "pacman -Syu returned non-zero (продолжаю)"

# pacman-пакеты
for pkg in "${PACMAN_PKGS[@]}"; do
  if install_with_pacman "$pkg"; then
    log "OK pacman: $pkg"
  else
    log "pacman не нашёл/не установил $pkg — помечаю для попытки через AUR"
    AUR_PKGS+=("$pkg")
  fi
done

# Ожидаем наличие yay (т.к. HyDE должен его установить). Если не появится — пропускаем AUR.
WAIT_SECONDS=120
SLEEP_INTERVAL=5
elapsed=0
yay_available=false

log "Ожидаю появления команды 'yay' (таймаут ${WAIT_SECONDS}s), т.к. HyDE может её установить..."
while [ "$elapsed" -lt "$WAIT_SECONDS" ]; do
  if command -v yay &>/dev/null; then
    yay_available=true
    break
  fi
  sleep "$SLEEP_INTERVAL"
  elapsed=$((elapsed + SLEEP_INTERVAL))
done

if [ "$yay_available" = true ]; then
  log "Найден yay — ставлю AUR-пакеты (${#AUR_PKGS[@]})"
  for pkg in "${AUR_PKGS[@]}"; do
    log "Попытка AUR: $pkg"
    if install_with_yay "$pkg"; then
      log "OK yay: $pkg"
    else
      log "Ошибка установки AUR: $pkg"
      failed_steps+=("AUR install failed: $pkg")
    fi
  done
else
  log "WARN: yay не появился за ${WAIT_SECONDS}s — пропускаю установку AUR-пакетов."
  for p in "${AUR_PKGS[@]}"; do
    failed_steps+=("AUR skipped (no yay): $p")
  done
fi

# --- Финальный отчёт ---
stage "Отчёт"
log "Лог файл: $LOGFILE"
if [ "${#installed_pkgs[@]}" -gt 0 ]; then
  log "Установленные пакеты:"
  for p in "${installed_pkgs[@]}"; do log "  - $p"; done
else
  log "Нет установленных пакетов (или они уже были установлены ранее)."
fi

if [ "${#failed_steps[@]}" -gt 0 ]; then
  log "Были проблемы/пропуски:"
  for f in "${failed_steps[@]}"; do log "  - $f"; done
  exit 2
else
  log "Готово — все шаги завершены успешно. Няшка одобряет 😼"
  exit 0
fi
