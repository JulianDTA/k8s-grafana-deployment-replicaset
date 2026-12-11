# Grafana en Kubernetes con Deployment y ReplicaSet

**Asignatura:** Configuración de cluster (Docker Swarm / Kubernetes) · **Práctica P2** · Tarea individual
**Autor:** JulianDTA
**Repositorio:** https://github.com/JulianDTA/k8s-grafana-deployment-replicaset

Despliegue de **Grafana** (plataforma de visualización y monitorización) en un cluster Kubernetes de 3 nodos, aplicando los conceptos de **Deployment** y **ReplicaSet**: réplicas, auto-reparación, escalado, actualización gradual (rolling update) y rollback. La plataforma se expone fuera del cluster con un **Service NodePort**.

---

## 1. Entorno

| Elemento | Valor |
|---|---|
| Cluster | [kind](https://kind.sigs.k8s.io/) `cluster-p2` (Kubernetes dentro de Docker Desktop) |
| Nodos | 1 control-plane + 2 workers |
| Kubernetes | v1.37.0 |
| Plataforma | Grafana OSS `grafana/grafana:11.3.0` (y `11.4.0` para el rolling update) |
| Exposición | Service `NodePort` 30300 → http://localhost:30300 |

![Nodos del cluster](capturas/01-cluster.png)

## 2. Arquitectura

```mermaid
flowchart LR
    U[Navegador<br/>localhost:30300] --> S[Service grafana<br/>NodePort 30300 → 3000]
    subgraph ns[Namespace monitoring]
        D[Deployment grafana<br/>replicas: 3] -->|crea y gestiona| RS[ReplicaSet grafana-xxxx]
        RS -->|mantiene 3| P1[Pod grafana]
        RS --> P2[Pod grafana]
        RS --> P3[Pod grafana]
        S -->|app=grafana| P1 & P2 & P3
        CM[ConfigMaps<br/>datasource + dashboard] -.montados en.-> P1 & P2 & P3
        SEC[Secret<br/>usuario admin] -.variables de entorno.-> P1 & P2 & P3
    end
```

- **Deployment** `grafana`: declara el estado deseado (3 réplicas, imagen, estrategia `RollingUpdate`).
- **ReplicaSet**: lo crea el Deployment automáticamente. Su única tarea es que haya *exactamente* N Pods con la etiqueta `app=grafana`.
- **Pods**: cada uno ejecuta un contenedor Grafana. Son desechables: el disco es `emptyDir` y toda la configuración viene de ConfigMaps/Secret, por eso cualquier réplica sirve el mismo dashboard.
- **Service NodePort**: punto de entrada único y estable; balancea entre los Pods listos (`readinessProbe`).

## 3. Conceptos

| | Pod | ReplicaSet | Deployment |
|---|---|---|---|
| Qué es | Unidad mínima: uno o más contenedores | Controlador que mantiene N copias de un Pod | Controlador que gestiona ReplicaSets |
| Si un Pod muere | Se pierde | Crea otro para volver a N | (lo hace su ReplicaSet) |
| Escalar | No | Sí (`replicas`) | Sí (`kubectl scale`) |
| Cambiar la imagen | Hay que recrearlo | No actualiza los Pods existentes | Rolling update: crea un ReplicaSet nuevo y migra los Pods poco a poco |
| Historial / rollback | No | No | Sí (`rollout history` / `rollout undo`) |

En la práctica **no se crean ReplicaSets a mano**: se crea un Deployment y él gestiona los ReplicaSets. En el apartado 6.8 se compara con un ReplicaSet independiente para ver la diferencia.

## 4. Estructura del repositorio

```
k8s/
  00-namespace.yaml               Namespace "monitoring"
  01-secret.yaml                  Usuario/contraseña admin (valores de demo)
  02-configmap-provisioning.yaml  Fuente de datos + dashboard de Grafana como código
  03-deployment.yaml              Deployment (3 réplicas, RollingUpdate, probes, recursos)
  04-service.yaml                 Service NodePort 30300
  extra/replicaset-standalone.yaml  ReplicaSet sin Deployment (comparación)
kind-cluster.yaml                 Cluster local de 3 nodos
scripts/demo.ps1                  Ejecuta toda la demostración y guarda las evidencias
evidencias/                       Salida de texto de cada paso
capturas/                         Capturas de pantalla
```

### Puntos clave del Deployment ([k8s/03-deployment.yaml](k8s/03-deployment.yaml))

```yaml
spec:
  replicas: 3
  revisionHistoryLimit: 5
  selector:
    matchLabels: { app: grafana }
  strategy:
    type: RollingUpdate
    rollingUpdate: { maxUnavailable: 1, maxSurge: 1 }
  template:
    metadata:
      labels: { app: grafana, tier: frontend }
    spec:
      containers:
        - name: grafana
          image: grafana/grafana:11.3.0
          readinessProbe: { httpGet: { path: /api/health, port: http }, timeoutSeconds: 3 }
          livenessProbe:  { httpGet: { path: /api/health, port: http },
                            initialDelaySeconds: 60, timeoutSeconds: 30, failureThreshold: 10 }
          resources:
            requests: { cpu: 100m, memory: 128Mi }
            limits:   { cpu: 500m, memory: 512Mi }
```

## 5. Cómo reproducirlo

Requisitos: Docker Desktop, `kubectl` y `kind`.

```powershell
kind create cluster --config kind-cluster.yaml
kubectl apply -f k8s/
kubectl -n monitoring rollout status deployment/grafana
```

Abrir http://localhost:30300 (acceso anónimo de solo lectura; admin: ver `k8s/01-secret.yaml`).

Demostración completa con evidencias: `powershell -ExecutionPolicy Bypass -File scripts\demo.ps1`

Limpieza: `kind delete cluster --name cluster-p2`

## 6. Evidencias

Todas las capturas de terminal salen de [scripts/demo.ps1](scripts/demo.ps1); el texto completo de cada paso está en [evidencias/](evidencias/).

### 6.1 Aplicar la configuración

`kubectl apply -f k8s/` crea el Namespace, el Secret, los 3 ConfigMaps, el Deployment y el Service. El rollout termina cuando las 3 réplicas están disponibles.

![kubectl apply](capturas/02-apply.png)

### 6.2 Deployment → ReplicaSet → Pods

El Deployment `grafana` (3/3 disponibles, estrategia `RollingUpdate` con `maxUnavailable: 1` y `maxSurge: 1`) ha creado el ReplicaSet `grafana-85d64ff56b`. El sufijo es el hash de la plantilla del Pod (`pod-template-hash`), que también se añade como etiqueta a cada Pod.

![Deployment, ReplicaSet y Pods](capturas/03-deployment-replicaset-pods.png)

La cadena de propiedad se ve en `ownerReferences`: el ReplicaSet está *Controlled By: Deployment/grafana* y cada Pod pertenece al ReplicaSet. El scheduler reparte los Pods entre los dos workers.

![Propietario de cada Pod](capturas/04-replicaset-owner.png)

### 6.3 Exposición de la plataforma

El Service `grafana` es de tipo `NodePort` (`80:30300/TCP`). Su EndpointSlice apunta a las IP de los 3 Pods, y `http://localhost:30300/api/health` responde desde fuera del cluster.

![Service y endpoints](capturas/05-service-exposicion.png)

Grafana en el navegador (http://localhost:30300): el dashboard **"Cluster P2 - Demo Deployment y ReplicaSet"** y la fuente de datos **TestData** no se crearon a mano, sino que se cargan desde los ConfigMaps al arrancar cada réplica.

![Dashboard de Grafana](capturas/12-grafana-dashboard.png)

| Login de administrador | API de salud |
|---|---|
| ![Login](capturas/13-grafana-login.png) | ![Health](capturas/14-grafana-api-health.png) |

### 6.4 Auto-reparación (ReplicaSet)

Se borra a mano el Pod `grafana-85d64ff56b-6pkk5`. A los 3 segundos el ReplicaSet ya ha creado `grafana-85d64ff56b-7c2jw` para volver a las 3 réplicas deseadas. El evento `SuccessfulCreate` del `replicaset-controller` lo confirma.

![Auto-reparación](capturas/06-autorreparacion.png)

### 6.5 Escalado horizontal

`kubectl scale deployment grafana --replicas=5` sube el ReplicaSet de 3 a 5 Pods, repartidos entre `cluster-p2-worker` y `cluster-p2-worker2`. Al volver a 3, el ReplicaSet elimina los 2 sobrantes.

![Escalado](capturas/07-escalado.png)

### 6.6 Rolling update (Deployment)

Al cambiar la imagen a `grafana/grafana:11.4.0`, el Deployment crea un **segundo ReplicaSet** (`grafana-86d5d89cc7`) y mueve los Pods de uno a otro, respetando `maxSurge`/`maxUnavailable`:

| Paso | `85d64ff56b` (11.3.0) | `86d5d89cc7` (11.4.0) |
|---|---|---|
| Inicio | 3 | 0 |
| 1 | 2 | 1 |
| 2 | 2 | 2 |
| 3 | 1 | 3 |
| Fin | 0 | 3 |

El ReplicaSet antiguo no se borra: queda con 0 réplicas para poder volver atrás (`revisionHistoryLimit: 5`).

![Rolling update](capturas/08-rolling-update.png)

### 6.7 Rollback

`kubectl rollout undo` vuelve a la versión 11.3.0 **reutilizando el ReplicaSet original** `grafana-85d64ff56b` (misma plantilla, mismo hash), que pasa a ser la revisión 3. El historial conserva el motivo de cada cambio (`kubernetes.io/change-cause`).

![Rollback](capturas/09-rollback.png)

### 6.8 Comparación: ReplicaSet sin Deployment

Con un ReplicaSet creado a mano ([k8s/extra/replicaset-standalone.yaml](k8s/extra/replicaset-standalone.yaml)) se cambia la imagen a 11.4.0: la plantilla del ReplicaSet cambia, pero **los Pods que ya existían siguen en 11.3.0**. El ReplicaSet solo cuenta Pods; no actualiza, no tiene historial y no permite rollback. Por eso se usa siempre a través de un Deployment.

![ReplicaSet independiente](capturas/10-replicaset-standalone.png)

### 6.9 Estado final

3 Pods de 11.3.0 en ejecución, el Service NodePort expuesto y los dos ReplicaSets (uno activo y otro guardado para rollback). Los Pods `grafana-rs-manual-*` aparecen terminando porque el ReplicaSet de comparación se acaba de borrar.

![Estado final](capturas/11-estado-final.png)

### 6.10 Incidencia y ajuste de las sondas

En una prueba anterior, con el equipo muy cargado, `/api/health` tardaba más de 1 s (el timeout por defecto) y la `livenessProbe` reiniciaba contenedores que estaban sanos. Se ajustaron las sondas con los valores del chart oficial de Grafana: `timeoutSeconds: 30`, `failureThreshold: 10` e `initialDelaySeconds: 60` en liveness, y `timeoutSeconds: 3` en readiness. Con este cambio, si una réplica responde lenta, la readiness la saca del Service temporalmente, pero no se reinicia. En la ejecución final hubo 0 reinicios.

## 7. Usos

### Usos de Grafana

- **Monitorización de infraestructura**: CPU, memoria, disco y red de servidores y nodos de Kubernetes (con Prometheus como fuente de datos).
- **Observabilidad de aplicaciones**: latencia, errores y peticiones por segundo de APIs y microservicios; logs con Loki y trazas con Tempo en el mismo panel.
- **Alertas**: reglas que avisan por correo, Slack o Teams cuando una métrica supera un umbral.
- **Dashboards de negocio**: ventas, usuarios activos o KPIs leyendo directamente de MySQL, PostgreSQL o Elasticsearch.
- **IoT y datos en tiempo real**: sensores y series temporales desde InfluxDB.

### Usos de Deployment y ReplicaSet

- **Alta disponibilidad**: con 3 réplicas repartidas en 2 nodos, si cae un Pod o un nodo el servicio sigue respondiendo y el ReplicaSet repone los Pods que falten.
- **Escalado horizontal**: subir réplicas en picos de carga (`kubectl scale`, o automáticamente con un HorizontalPodAutoscaler) y bajarlas después.
- **Actualizaciones sin corte**: el rolling update cambia la versión Pod a Pod; el Service solo envía tráfico a Pods listos.
- **Rollback rápido**: si una versión falla, `kubectl rollout undo` vuelve al ReplicaSet anterior en segundos.
- **Infraestructura como código**: todo el estado está en YAML versionado en Git, reproducible en cualquier cluster (desarrollo, pruebas, producción).
- **Despliegues controlados**: `maxSurge`/`maxUnavailable` permiten decidir cuánta capacidad se pierde o se añade durante un cambio; es la base de estrategias como blue/green o canary.

## 8. Conclusiones

- El **ReplicaSet** garantiza el número de réplicas: repuso un Pod borrado en segundos y siguió los cambios de escala sin intervención manual.
- El **Deployment** añade lo que le falta al ReplicaSet: actualizaciones graduales sin corte de servicio, historial de versiones y rollback, todo gestionando ReplicaSets por debajo.
- Para que una aplicación se pueda replicar, cada Pod tiene que ser **desechable**: aquí la configuración vive en ConfigMaps y Secrets, y no en el disco del contenedor.
- El **Service** desacopla el acceso de los Pods concretos: la URL `localhost:30300` no cambió durante el escalado, la auto-reparación, el rolling update ni el rollback.
- Las **sondas** hay que ajustarlas a la aplicación real: con los valores por defecto, Kubernetes puede reiniciar contenedores sanos.
- Para producción: guardar el estado de Grafana en una base de datos compartida (PostgreSQL/MySQL) en lugar de SQLite por réplica, gestionar los Secrets fuera del repositorio y exponer el servicio con un Ingress y TLS en lugar de NodePort.
