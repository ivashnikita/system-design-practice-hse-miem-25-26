# Домашнее задание 3

## Состояние кластера Patroni

![img.png](img.png)

**Состав кластера:**
- **Кластер:** demo (ID: 7583847281854566423)
- **Ноды:** 3 (patroni1, patroni2, patroni3)
- **Лидер (Master):** patroni3 (172.20.0.5) - running, Timeline 1
- **Реплики:**
  - patroni1 (172.20.0.3) - streaming, Lag = 0
  - patroni2 (172.20.0.8) - streaming, Lag = 0

**Репликация:** Все реплики полностью синхронизированы с мастером (Lag = 0, Receive LSN = Replay LSN = 0/404FB30).

## Состояние HAProxy

![img_1.png](img_1.png)

**Бэкенды:**

1. **primary** (запись):
   - patroni3: UP - активный мастер
   - patroni1, patroni2: DOWN - реплики не обслуживают запросы на запись

2. **replicas** (чтение):
   - patroni1: UP (вес 1/1)
   - patroni2: UP (вес 1/1)
   - patroni3: DOWN - мастер не обслуживает запросы на чтение

HAProxy корректно распределяет трафик: запись идет на мастер (patroni3), чтение - на реплики (patroni1, patroni2).

## Подключение к базе данных

**Порты:**
- `5002` - запись (мастер)
- `5001` - чтение (реплики)

Выполнен SQL скрипт создания таблиц `owners` и `events` через:
```bash
psql -h localhost -p 5002 -U postgres -d postgres
```

## Настройка Grafana

1. Создать data source Prometheus: `http://localhost:3000` -> Configuration -> Data Sources -> Add Prometheus
   - URL: `http://prometheus:9090`
   - Save & Test
2. Получить UID data source из URL: `http://localhost:3000/datasources/edit/XXXXXXXX`
3. Заменить UID во всех JSON файлах в `grafana_dashboards/`:
   ```json
   "datasource": {
     "uid": "полученный_UID"
   }
   ```
4. Импортировать дашборды: Dashboards -> Import -> Upload JSON

## Тест 1: Остановка реплики Patroni

Остановлена нода **patroni2** (реплика):
```bash
docker stop demo-patroni2
```

**Состояние кластера после остановки:**

![img_2.png](img_2.png)

- patroni2: stopped (остановлен)
- patroni1: Replica, streaming (работает)
- patroni3: Leader, running (мастер работает)

**Логи traffic-generator.py:**

![img_3.png](img_3.png)

Приложение продолжает работать без ошибок - выполняются INSERT и READ операции.

**Состояние HAProxy:**

![img_4.png](img_4.png)

- **primary**: patroni3 UP (мастер доступен)
- **replicas**: patroni1 UP, patroni2 DOWN (одна реплика для чтения доступна)

**Вывод:** Остановка одной реплики не влияет на работу приложения. Запись идет на мастер, чтение - на оставшуюся реплику (patroni1).

## Тест 2: Остановка лидера

Остановлен patroni3 (мастер).

Логи traffic-generator.py:

![img_5.png](img_5.png)

Кратковременная потеря соединения (~14 сек), затем автоматическое переподключение к новому мастеру.

HAProxy:

![img_6.png](img_6.png)

patroni1 стал новым мастером в бэкенде primary.

Состояние кластера:

![img_7.png](img_7.png)

patroni1 - новый лидер, Timeline изменился с 1 на 2 (произошел failover).

Вывод: Автоматический failover работает, переизбрание лидера за ~14 секунд.

## Тест 3: Остановка ноды etcd

Остановлен demo-etcd1.

Состояние кластера:

![img_8.png](img_8.png)

Patronictl выдает WARNING и ERROR о недоступности etcd1, но кластер продолжает работать. patroni1 - лидер, реплики в состоянии streaming.

Логи traffic-generator.py:

![img_9.png](img_9.png)

Приложение работает без ошибок, INSERT и READ операции выполняются.

Вывод: Потеря одной ноды etcd не влияет на работу кластера. etcd сохраняет кворум (2 из 3), Patroni продолжает управление.

## Тест 4: Остановка 2 из 3 нод etcd

Остановлены demo-etcd1 и demo-etcd2 (работает только 1 из 3).

Состояние кластера:

![img_10.png](img_10.png)

Множественные ERROR при попытке подключения к etcd. Patroni не может получить информацию о кластере из-за потери кворума etcd.

Логи traffic-generator.py:

![img_11.png](img_11.png)

Повторяющиеся ошибки Connection failed - приложение не может подключиться к базе данных.

Вывод: При потере кворума etcd (1 из 3 нод) Patroni теряет способность управлять кластером. Приложение не может работать с БД. Кластер недоступен.

## Тест 5: Остановка HAProxy

Остановлен demo-haproxy.

Логи traffic-generator.py:

![img_12.png](img_12.png)

Connection refused - приложение не может подключиться к порту 5002. HAProxy остановлен, доступ к БД потерян, хотя сам кластер PostgreSQL работает.

Вывод: HAProxy является единой точкой отказа (SPOF). При его остановке приложение теряет доступ к БД.

Решение в production:
- Несколько экземпляров HAProxy на разных хостах
- Keepalived/VRRP для управления виртуальным IP (VIP)
- При отказе одного HAProxy VIP переключается на другой
- Альтернативы: внешний load balancer или DNS-based balancing

## Мониторинг Grafana

Дашборд Patroni Primary/Secondary:

![img_13.png](img_13.png)

Виден failover около 02:24 - переключение мастера с patroni3 на patroni1. Падение метрик около 02:30 при тестах с потерей кворума etcd и остановке HAProxy.

Дашборд PostgreSQL метрики:

![img_14.png](img_14.png)

Active sessions, transactions, INSERT/SELECT операции стабильны во время нормальной работы. Резкое падение около 02:30 при тестах 4-5 (потеря кворума etcd и остановка HAProxy). Cache Hit Rate ~99%.

Дашборд Rows и QPS:

![img_15.png](img_15.png)

QPS стабильно ~6 запросов/сек. Падение активных подключений и операций около 02:33-02:35 соответствует тестам с недоступностью кластера.