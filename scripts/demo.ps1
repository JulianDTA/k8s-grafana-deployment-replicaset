# Despliega Grafana y demuestra las funciones de Deployment y ReplicaSet.
# Cada paso guarda su salida en evidencias/NN-*.txt para el informe.
# Uso (desde la raíz del repo):  powershell -ExecutionPolicy Bypass -File scripts\demo.ps1
$ErrorActionPreference = 'Continue'
$root = Split-Path $PSScriptRoot -Parent
$ev = Join-Path $root 'evidencias'
New-Item -ItemType Directory -Force $ev | Out-Null
$ns = 'monitoring'

function Save-Step([string]$file, [string]$title, [scriptblock]$cmds) {
    $out = New-Object System.Collections.Generic.List[string]
    $out.Add("### $title")
    foreach ($c in ($cmds.ToString().Trim() -split "`n")) {
        $c = $c.Trim(); if (-not $c) { continue }
        $out.Add("PS> $c")
        $res = Invoke-Expression $c 2>&1 | Out-String -Width 220
        $out.Add($res.TrimEnd())
        $out.Add('')
    }
    $text = $out -join "`n"
    Set-Content -Path (Join-Path $ev $file) -Value $text -Encoding utf8
    Write-Host $text
}

Save-Step '01-cluster.txt' 'Cluster: nodos disponibles' {
kubectl cluster-info
kubectl get nodes -o wide
}

Save-Step '02-apply.txt' 'Aplicar manifiestos (Namespace, Secret, ConfigMaps, Deployment, Service)' {
kubectl apply -f k8s/
kubectl -n monitoring rollout status deployment/grafana --timeout=300s
}

Save-Step '03-deployment-replicaset-pods.txt' 'Deployment -> ReplicaSet -> Pods' {
kubectl -n monitoring get deployment,replicaset,pods -o wide --show-labels
kubectl -n monitoring describe deployment grafana
}

$rs = kubectl -n $ns get rs -l app=grafana -o jsonpath='{.items[0].metadata.name}'
Save-Step '04-replicaset-owner.txt' 'El ReplicaSet pertenece al Deployment y los Pods al ReplicaSet' {
kubectl -n monitoring describe replicaset $rs
kubectl -n monitoring get pods -l app=grafana -o 'custom-columns=POD:.metadata.name,OWNER-KIND:.metadata.ownerReferences[0].kind,OWNER:.metadata.ownerReferences[0].name,NODE:.spec.nodeName'
}

Save-Step '05-service-exposicion.txt' 'Exposición: Service NodePort y endpoints' {
kubectl -n monitoring get service grafana -o wide
kubectl -n monitoring get endpointslices -l kubernetes.io/service-name=grafana
(Invoke-WebRequest -UseBasicParsing http://localhost:30300/api/health).Content
}

# --- Auto-reparación: borrar un Pod y ver cómo el ReplicaSet crea otro ---
$victim = kubectl -n $ns get pods -l app=grafana -o jsonpath='{.items[0].metadata.name}'
Save-Step '06-autorreparacion.txt' "Auto-reparación: se borra el Pod $victim" {
kubectl -n monitoring get pods -l app=grafana
kubectl -n monitoring delete pod $victim --wait=false
Start-Sleep 3
kubectl -n monitoring get pods -l app=grafana
kubectl -n monitoring wait --for=condition=Ready pods -l app=grafana --timeout=180s
kubectl -n monitoring get pods -l app=grafana
kubectl -n monitoring get events --field-selector involvedObject.kind=ReplicaSet --sort-by=.lastTimestamp
}

# --- Escalado horizontal ---
Save-Step '07-escalado.txt' 'Escalado: de 3 a 5 réplicas y vuelta a 3' {
kubectl -n monitoring scale deployment grafana --replicas=5
kubectl -n monitoring rollout status deployment/grafana --timeout=300s
kubectl -n monitoring get deployment,replicaset,pods -l app=grafana -o wide
kubectl -n monitoring scale deployment grafana --replicas=3
kubectl -n monitoring rollout status deployment/grafana --timeout=300s
kubectl -n monitoring get deployment,replicaset -l app=grafana
}

# --- Rolling update: cambiar la imagen crea un ReplicaSet nuevo ---
Save-Step '08-rolling-update.txt' 'Rolling update a grafana 11.4.0 (nuevo ReplicaSet)' {
kubectl -n monitoring set image deployment/grafana grafana=grafana/grafana:11.4.0
kubectl -n monitoring annotate deployment/grafana kubernetes.io/change-cause="Actualización a grafana 11.4.0" --overwrite
kubectl -n monitoring rollout status deployment/grafana --timeout=300s
kubectl -n monitoring get replicaset -l app=grafana -o wide
kubectl -n monitoring rollout history deployment/grafana
kubectl -n monitoring describe deployment grafana
}

# --- Rollback: vuelve a usarse el ReplicaSet anterior ---
Save-Step '09-rollback.txt' 'Rollback a la revisión anterior (11.3.0)' {
kubectl -n monitoring rollout undo deployment/grafana
kubectl -n monitoring rollout status deployment/grafana --timeout=300s
kubectl -n monitoring get replicaset -l app=grafana -o wide
kubectl -n monitoring rollout history deployment/grafana
kubectl -n monitoring get pods -l app=grafana -o 'custom-columns=POD:.metadata.name,IMAGE:.spec.containers[0].image,NODE:.spec.nodeName,STATUS:.status.phase'
}

# --- ReplicaSet "a mano" (sin Deployment), para comparar ---
Save-Step '10-replicaset-standalone.txt' 'ReplicaSet independiente: mantiene réplicas, pero no actualiza Pods' {
kubectl apply -f k8s/extra/replicaset-standalone.yaml
kubectl -n monitoring wait --for=condition=Ready pods -l app=grafana-rs-manual --timeout=180s
kubectl -n monitoring get rs grafana-rs-manual -o wide
kubectl -n monitoring set image rs/grafana-rs-manual grafana=grafana/grafana:11.4.0
Start-Sleep 5
kubectl -n monitoring get rs grafana-rs-manual -o wide
kubectl -n monitoring get pods -l app=grafana-rs-manual -o 'custom-columns=POD:.metadata.name,IMAGE:.spec.containers[0].image'
kubectl -n monitoring delete rs grafana-rs-manual
}

Save-Step '11-estado-final.txt' 'Estado final' {
kubectl -n monitoring get all -o wide
kubectl -n monitoring get configmap,secret
}
