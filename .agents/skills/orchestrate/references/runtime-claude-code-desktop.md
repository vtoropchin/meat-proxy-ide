# Адаптер v3: Claude Code Desktop (`transport: session`)

Читайте этот файл, только если текущий клиент — Claude Code Desktop с инструментами сессий.
Общая модель возможностей и выбор транспорта — в [runtime.md](runtime.md); для других клиентов
этот файл не применяется. Имена ниже относятся к Desktop, не стандарту Agent Skills.
Проверяйте фактические схемы инструментов: текст скила не создаёт возможностей.
Общие схемы, Git policy, бюджет и audit — в [contracts.md](contracts.md).

## Возможности и адреса

| Действие | Инструмент | Что подтвердить |
|---|---|---|
| Собственный ID/проект | `mcp__ccd_session_mgmt__get_session` с self | originCwd/cwd и реальный local_... ID |
| Настоящая child-сессия | `mcp__ccd_session__start_session` | Допустимый initiation, fresh prompt/background, общий checkout |
| Двусторонняя связь | `SendMessage` или `mcp__ccd_session_mgmt__send_message` | Реальный адрес и статус доставки/очереди |
| Сверка запусков | `mcp__ccd_session_mgmt__list_sessions` с linked:true | Фактические IDs/состояния своих связанных сессий |
| Сомнительный запуск | get_session / адресный list_events | Launch token, задача, источник и актуальное назначение |
| Модель/усилие child (TUNE) | `mcp__ccd_session_mgmt__get_session`; `mcp__ccd_session_mgmt__set_session_effort`, `mcp__ccd_session_mgmt__set_session_model` | Фактические model/effort после bind и после исправления |
| Заголовок (TITLE) | `title` в `start_session`; `mcp__ccd_session_mgmt__set_session_title` для своей и child-сессии | Фактическая схема; результат вызова |

Нужны все три возможности: start, адресуемая двусторонняя связь и сверка. Когда они есть,
используйте `session`: Agent/Workflow без решения пользователя не заменяют сессии (кроме
scout/planner — «Scout и planner — субагентом в ходе пользователя» ниже), а Desktop
не подменяется CLI/tmux/SDK, новым MCP или другим скрытым механизмом. Если какой-то из трёх
нет, выбирайте транспорт по [runtime.md](runtime.md).
Сохраняйте фактические local_... IDs. Короткий name допустим как адрес только если клиент
его вернул/разрешил. Источник ready/report проверяется по каналу, не тексту sender.

## Запуск и bind

Одна цель orchestrate включает автономные child-запуски parent и следующие волны в scope,
если клиент их разрешает. Не спрашивайте на каждую волну и не меняйте initiation ради обхода.
Отказ сначала проверьте на разрешённые альтернативы; если их нет — настоящий policy blocker.
Desktop разрешает `start_session` только в ходе, начатом словами пользователя; в ходе по
событию (сообщение child, уведомление) запуск отклоняется — см. «Запуск в ходе по событию».

| Параметр | Значение и условие |
|---|---|
| context | `fresh`, без всей беседы parent |
| prompt | Полное назначение v3 с решениями/критериями/правами, точными доступными brief/design/dev/worker/bootstrap refs и launch token |
| background | Самодостаточный контекст минимум 80 символов, не «см. разговор» |
| initiation | `user_asked` только при действительном запросе на работу в сессиях и допустимой для tool задаче |
| use_worktree | `true` для writer и integrator в `worktree-integration/v1`; `false` для read-only ролей и запасной линейной policy |
| source_branch | Для writer и integrator с `use_worktree: true` — всегда явно: локальная ветка, от которой нужен worktree (`orch/<run>/integration` для writer и integrator; она создана parent от `start_oid`). Без него Desktop создаёт worktree от remote default branch (`origin/<default>`), а не от локальной ветки |
| branch_name | `orch/<run>/<task>`, если схема его принимает; иначе writer после grant делает `git switch -c` от HEAD |
| name/title/model | Короткие handle/title; модель из фактически доступных, в рамках решений пользователя |
| title (заголовок) | Проект, вертикальная черта и роль/задача (`runtime.project_name`), см. раздел «Заголовки сессий» |

До start сохраните handle/token и launch intent в memo, после — returned ID и bind.
Неясный исход/ошибка настройки не разрешают второй start: сначала установите, создан ли первый.
Parent проверяет доступность refs, child читает их напрямую. Inline нужны лишь решения человека
и нетранслируемый контекст; при недоступности bootstrap пути — сам bootstrap и его контракт.

**База worktree.** Локальная цель, опережающая remote, без `source_branch` даёт worktree от
устаревшей базы (наблюдалось 17.11.2026: worktree от `origin/main` на 13 коммитов позади
локального `main`). Поэтому `source_branch` обязателен, а ready writer всё равно проходит
гейт базы по `base_check` ([контракт](contracts.md#writer-в-своём-worktree)): параметр клиента
снижает вероятность расхождения, гейт его ловит. Совпадение `source_branch` с нужной точкой
сверяйте по `base_check`, не по имени ветки.

Не передавайте cwd/host/preset/другой проект без решения пользователя и проверки назначения.
Не включайте cloud/offer там, где запрещено. Worktree для writer — по `use_worktree` клиента;
если клиент его не даёт, parent создаёт worktree сам (`git worktree add`) и передаёт путь в
brief. Нет ни того, ни другого — запасная линейная policy, не обход через другой проект.
Не меняйте parent model/effort/permissions, browser/MCP или настройки. Обычный выбор доступной
модели/режима делайте сами по цели/контексту и кратко сообщайте; явные mode/cap/budget сохраняйте.
Не угадывайте version ID модели по памяти. Профиль и модель child — по
[выбору модели](model-selection.md); ниже порога качества разрешённой альтернативы нет — blocker.

**Потолок усилия child.** Схема `start_session` допускает effort только «at or below yours»
(наблюдалось 10.12.2026): `effort_values` child ограничены фактическим усилием parent.
На шаге 1 прочитайте его из `get_session` с self и запишите `effort_cap`; значения выше
потолка в `effort_values` не включайте. Уровень назначения выше потолка получает значение
потолка, в control — `{level, value, cap}` ([усилие](model-selection.md#уровень-усилия-уровень-рассуждений)).

**Сверка модели и усилия после bind** (гейт фактической модели, SKILL.md шаг 4). Параметры
запуска клиент может не применить: наблюдалось 10–11.12.2026 — обе карточки
`own_initiative`, запрошенные с effort `high`, стартовали на `low`, и это нашлось только по
самоотчёту child. После bind **любой** child-сессии, до grant:

1. `mcp__ccd_session_mgmt__get_session` с её local_... ID: фактические model и effort.
2. Сравните с блоком `model` в control: модель — с `model_id`, усилие — с `effort.value`
   (уже ограниченным `cap`). Совпало — шаг 5.
3. Расхождение — `mcp__ccd_session_mgmt__set_session_effort` до `effort.value`; модель —
   `mcp__ccd_session_mgmt__set_session_model`, если схема её принимает для child.
   Это настройка child в рамках решения в control, не смена настроек parent.
4. Снова `get_session`: значения должны совпасть.
5. В control назначения — `model.observed: {before: {model, effort}, after: {model, effort},
   fixed_by: <none|set_session_effort|set_session_model>}`; grant — только после совпадения.

Клиент отказал в исправлении или повторный `get_session` не совпал — grant не выдавайте и
одним вопросом спросите пользователя (поднять уровень в интерфейсе сессии либо принять
отклонение); у verifier, оказавшегося слабее автора, отклонение не принимается. Ready child
со своими model/effort — подсказка, не замена `get_session`.

## Заголовки сессий

Формат и правила проекта — в [runtime.md](runtime.md) (TITLE). В Desktop: свою сессию
parent переименовывает `set_session_title` с self ID после определения проекта (шаг 1);
child получает заголовок в параметре `title` у `start_session`, а если параметр недоступен
или отклонён — `set_session_title` с её local_... ID сразу после bind. Перед переименованием
сверьте текущий заголовок: начинается с «<Проект> | » — не меняйте. Клиент запросил
подтверждение или отказал (заголовок задан пользователем) — не повторяйте и не обходите,
не меняйте permissions; отметьте в итоге. Это не блокер запуска.

## Доставка и ожидание

Сообщения несут envelope текущего назначения. `delivered` означает доставку, `queued` —
ожидание обработки, не выполнение. Ошибка/таймаут не разрешает новую сессию. Между разными
permissions доставка может ждать подтверждения человека; неподтверждённый источник/доставка
оставляют ветку заблокированной. Автоматическое событие не является согласием пользователя.

Ждите только push-events, которые реально предоставляет клиент. Не опрашивайте
ListAgents/list_sessions в цикле, не отправляйте «готово?» и не создавайте Cron/loop/Monitor.
Ready обрабатывается адресно. Parent может завершить API-ход с сохранённым малым root/
current_frontier/control, затем по подлинному уведомлению продолжает без «продолжить?»
до финальной acceptance. Child не гарантирует пробуждение parent.
Desktop будит parent и по концу хода child без сообщения (`side-sessions-event`; наблюдалось
10–11.12.2026). Поэтому в brief writer, integrator и verifier задайте `checks.wait` по
[адаптеру Claude Code](runtime-claude-code.md#долгие-проверки-у-child-checkswait); такое
пробуждение без нового envelope — не событие: снова ждите и посчитайте его в расходе.

Resume читает малые записи, не весь brief/evidence/history, и не начинает разбиение заново.
Parent не читает source/diff/raw logs и не повторяет тесты. Содержательное list_events evidence
читает verifier; parent — только для конкретной сверки источника/token/управляющего блокера.
Если event-ход не допускает dispatch, выполняйте разрешённую обработку/независимую работу;
после проверки альтернатив недоступный dispatch — policy blocker, не поддельный user_asked.

## Запуск в ходе по событию

**Ограничение клиента** (наблюдалось 18.11.2026; сверяйте с фактическим ответом клиента):
`start_session` с `initiation: user_asked` работает только в ходе, начатом сообщением
пользователя. В ходе, начатом сообщением child или другим событием, он отклоняется
(«Start sessions only on the user's own words…»). Там остаётся только карточка
`initiation: own_initiative`, которую запускает пользователь; у неё **отбрасывается
`source_branch`**, а `model`/effort не гарантированы. Подделывать user_asked или менять
initiation ради обхода нельзя. Клиент может делать исключение для цепочки уведомлений
сразу после хода пользователя — на него не рассчитывайте: проверяет его только ответ вызова.

**Scout и planner — субагентом в ходе пользователя.** Наблюдалось 10–11.12.2026: scout-сессия
сдала отчёт сообщением, в ходе по событию запуск dev-lead с `user_asked` отклонён, dev-lead
и verifier ушли карточками (2 клика пользователя, потеряны `source_branch` и effort).
Поэтому короткие read-only роли без Git-результата (scout; planner, если его работа
укладывается в один вызов) в Desktop назначайте `transport: delegated` через `Agent`, а
сессии оставьте для writer, integrator и verifier:

- **Без истории parent.** `subagent_type` — не `fork` (fork наследует беседу); в
  `spawn_context` — `Agent subagent_type≠fork`. Scout в ready с `context: inherited` —
  результат не используйте, назначение повторите.
- **Модель и усилие.** `model` и `effort` у `Agent` передавайте явно по блоку `model` в
  control (выбор модели и усилия child предписан этим скилом); гейт фактической модели
  для субагента — по ready (`observed: unavailable`).
- **Memo.** Scout пишет факты в detail: в ready он подтверждает доступ к memo. Нет memo —
  этот scout идёт сессией, как прежде.
- **Тот же ход.** Gate- и exec-вызовы scout, затем planner (если нужен) и запуск writer
  `start_session` с `user_asked`, `source_branch`, model/effort идут в одном ходе
  пользователя. Сработало только если итог `Agent` вернулся результатом вызова в этом ходе.
  Запишите фактическое поведение в `mapping.result`: `sync` или `notify` (итог пришёл
  отдельным уведомлением — это уже ход по событию).
- **При `notify`.** Сразу в том же ходе пользователя, вместе со scout, предзапустите
  ожидаемого writer (обычно один dev-lead): brief говорит, что факты scout и уточнённые
  границы придут в grant. Это тот же предзапуск, что ниже; число writer до scout
  неизвестно — запускайте известного и следуйте запасному пути для остальных.

Метрика: 0 отказов `start_session` и 0 карточек для writer после scout; `base_check` writer
совпадает без ручной сверки. Без сопоставимых повторов (≥2) экономию не заявляйте.

Ограничение касается любого запуска после события: verifier после `branch_ready`,
integrator, разблокированных writer. Заранее данное согласие (`prelaunch_consent` в control)
его не снимает: наблюдалось 10.12.2026 — после `branch_ready` запуск integrator с
`user_asked` отклонён, хотя согласие было в control; работа стояла до хода пользователя.

**Основной рецепт — предзапуск.** В последнем ходе пользователя перед ожиданием запустите
сразу все ожидаемые event-зависимые child: integrator и финального verifier (при `batch` —
и reviewer). Запуск идёт тем же `user_asked`, что и writer, с теми же `source_branch`/model/
effort. Brief говорит, что недостающие данные придут в grant. Child читает brief, сдаёт
`ready` и ждёт grant без работы:

- **Integrator** запускается с `use_worktree: true`, `source_branch` = интеграционная ветка;
  в ready — свой worktree и HEAD = `integration_tip`. Grant с `merge_batch` (закреплённые
  `branch_tip_oid`) parent шлёт сообщением после `branch_ready` и гейта базы.
- **Verifier** в ready сообщает чистый worktree. Grant несёт закреплённый
  `integration_tip_oid`; после grant verifier сначала выполняет `git checkout --detach <tip>`
  (единственная его Git-мутация), записывает `git rev-parse HEAD` в detail и receipt;
  HEAD ≠ tip или грязный worktree — сразу `blocked`, проверка не начинается.
- **Независимость и pin не меняются:** verifier не видит работу до grant, tip закреплён
  parent, receipt сверяется как обычно. Сообщения (grant) в event-ходе разрешены — запуск
  не нужен, кликов пользователя нет.
- **Слот.** Предзапущенный child занимает слот с intent до release. При `active_limit: N`
  считайте его сразу; не хватает слотов — сначала writer, остальное — запасной путь ниже.
  Модель verifier выбирайте по профилю самого сильного ожидаемого автора, а не после сдачи.

Предзапуск неуместен, если состав integrator/verifier неизвестен до результата writer или
лимит не даёт слотов. Тогда — **запасной путь** (метрика успеха основного: 0 карточек и
0 кликов пользователя между `branch_ready` и стартом интеграции):

1. **Согласие заранее.** В последнем ходе пользователя перед ожиданием writer одним вопросом
   (одна кнопка) получите согласие на ожидаемые запуски: «после сдачи веток запустить
   integrator и независимого verifier в отдельных сессиях». Ответ сохраните в control как
   `prelaunch_consent` с ролями. Это решение о запуске, не acceptance и не grant.
2. **Event-ход после события.** Пробуйте обычный запуск, если согласие есть. Отказ клиента —
   не повод повторять или подменять initiation: переходите к шагу 3.
3. **Карточка вместо запуска.** Карточка `own_initiative` для verifier несёт в prompt
   закреплённый tip и инструкцию: в своём чистом worktree выполнить
   `git checkout --detach <tip>` (единственная Git-мутация verifier), в ready сообщить
   `git rev-parse HEAD` = tip; не совпало — blocked. После старта по клику обязательно
   пройдите «Сверку модели и усилия после bind» (выше): у карточки effort не гарантирован.
   Grant — только после совпадения с control; вопрос пользователю — лишь при отказе клиента
   в исправлении. Карточку не
   пересоздавайте ради `source_branch`: клиент его всё равно отбросит.
4. **Итог без verifier.** Если к решению пользователя о слиянии verifier не запущен или не
   сдал receipt, в итоге отдельной строкой: «final_git receipt отсутствует: <причина>»,
   `acceptance` не `accepted`. Ручная проверка владельца receipt не заменяет. Неиспользованную
   карточку отзовите `dismiss_task`.

## Git и клиентские ограничения

Применяйте [Git-delivery](contracts.md#git-delivery), не отдельный Desktop-вариант policy.
Captured target/start/baseline сохраняются независимо от metadata worktree клиента.
В `worktree-integration/v1` у каждого writer свой worktree и index; общие у них только refs
в common-dir, поэтому каждый двигает лишь свою ветку, а интеграционную — только integrator.
В запасной линейной policy общий checkout не даёт независимых index/refs: единственный Git-owner по отдельному git-grant
после content pass, сериализация по canonical worktree/git-dir/common-dir и общим refs.
Intent parent persist/get предшествует мутации; timeout не retry/release.

Higher-priority branch-first на default branch конфликтует с captured default target:
blocked до switch, не временная ветка вместо цели. Обязательный merge-based sync helper
(например, sync_with_base_branch) тоже означает blocked: не вызывайте merge и не обходите
обязательный helper ручной командой. Grant не отменяет реальных permission prompts;
нельзя менять permissions или поручать peer запрещённый эффект.

Полные baseline/commands/history/intent/reconcile остаются в назначенных child details.
Parent получает compact refs/OIDs/receipts. Content pass не accepted: после delivery нужен
independent final_git receipt с actual observed identity даже при unchanged tree.
Read-only verifier required артефакта сохраняет required/file_only и phase content/final_git,
не получает forced dev/commit и не подменяет результат на not_applicable.

## Навигация и жизненный цикл

Внутри Desktop ссылайтесь на реальную сессию как `[Название](#local_<реальный-id>)`:
используйте целиком возвращённый ID, не добавляйте local_ повторно. Эта ссылка не предназначена
для внешней публикации. Показ child рядом с parent возможен при поддержке клиента, но необязателен.

После release сохраняйте адрес для repair; автоматически архивировать/удалять сессии нельзя.
Worktree, созданный клиентом для сессии, убирается по правилам уборки
([параллельная доставка](parallel-delivery.md#7-уборка-и-таблица-остатков)): только влитый и чистый;
после влития интеграции в целевую ветку — вместе со всеми ветками запуска. Клиент сам их не
удаляет, пока сессия не архивирована: удаляйте `git worktree remove` без `--force`.
Видимость не скрывается: progress, final и permission prompts могут отображаться. Каждый
envelope/summary к parent ≤2000 символов; final и wrap-up — также каждый ≤2000. Подробная
peer-связь не должна попасть parent через auto-forward: нет безопасного канала — verifier
читает проверяемые источники. Нет доступа/evidence — blocked evidence_unavailable, не verbose
или file fallback. Не просите peer выполнить то, что запрещено вашей сессии.
