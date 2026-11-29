#!/usr/bin/env bash
# Ayudas de cómputo para los laboratorios con VM. No se ejecuta directamente.
# Requiere shared/common.sh y que el laboratorio defina RG.
# shellcheck disable=SC2034,SC2154
set -Eeuo pipefail

# Tamaños x64 pequeños, en orden de preferencia
VM_CANDIDATES=(Standard_B1s Standard_B2ats_v2 Standard_B2ts_v2 Standard_B2als_v2 Standard_B2ls_v2
  Standard_B1ms Standard_B2s Standard_DS1_v2 Standard_D2as_v4 Standard_D2as_v5
  Standard_D2s_v3 Standard_D2s_v5)

# Regiones permitidas por Azure Policy (por ejemplo, Azure for Students).
# Imprime una por línea; no imprime nada si no hay una política de ese tipo.
allowed_regions() {
  az policy assignment list \
    --query "[].[parameters.listOfAllowedLocations.value, parameters.allowedLocations.value][][]" \
    -o tsv | tr '[:upper:]' '[:lower:]' | sort -u
}

# free_vcpus <tabla de uso> <nombre de cuota>: vCPU libres; vacío si la cuota no aparece
free_vcpus() {
  awk -v name="$2" 'tolower($1) == tolower(name) { print $3 - $2; exit }' <<<"$1"
}

# pick_vm_size <región> <VM que faltan> <tamaños...>: imprime el primero disponible y con cuota
pick_vm_size() {
  local region="$1" count="$2" skus usage size family vcpus needed regional per_family
  shift 2
  skus="$(az vm list-skus -l "$region" --resource-type virtualMachines \
    --query "[?!(restrictions[?type=='Location'])].[name, family, (capabilities[?name=='vCPUs'].value)[0]]" \
    -o tsv)" || die "No se pudieron consultar los tamaños de VM en $region."
  usage="$(az vm list-usage -l "$region" --query "[].[name.value, currentValue, limit]" -o tsv)" ||
    die "No se pudo consultar la cuota de vCPU en $region."
  regional="$(free_vcpus "$usage" cores)"
  [[ -n "$regional" ]] || die "No se encontró la cuota regional de vCPU en $region."
  for size in "$@"; do
    family="" vcpus=""
    read -r _ family vcpus <<<"$(awk -v size="$size" '$1 == size { print; exit }' <<<"$skus")" || true
    [[ "$vcpus" =~ ^[0-9]+$ ]] || continue
    needed=$((vcpus * count))
    per_family="$(free_vcpus "$usage" "$family")"
    if ((needed > regional)) || { [[ -n "$per_family" ]] && ((needed > per_family)); }; then
      info "$region: $size existe, pero falta cuota (se necesitan $needed vCPU)" >&2
      continue
    fi
    printf '%s' "$size"
    return 0
  done
  info "$region: ningún tamaño candidato está disponible con la cuota actual" >&2
  return 1
}

# Errores de capacidad que "az vm list-skus" no siempre anticipa
CAPACITY_ERRORS='SkuNotAvailable|AllocationFailed|OverconstrainedAllocationRequest|OverconstrainedZonalAllocationRequest'

# create_vm <vm> <región> <tamaño> <"candidatos"> [argumentos de az vm create]
# Crea la VM. Si Azure no tiene capacidad para el tamaño, prueba el siguiente candidato
# con cuota en la misma región. El tamaño usado queda en VM_SIZE_USED.
create_vm() {
  local vm="$1" region="$2" size="$3" candidates=() remaining=() candidate errors
  read -r -a candidates <<<"$4"
  shift 4
  errors="$(mktemp)" || return 1
  while true; do
    info "Creando $vm en $region ($size)"
    if az vm create -g "$RG" -n "$vm" -l "$region" --size "$size" "$@" -o none 2>"$errors"; then
      cat "$errors" >&2
      rm -f "$errors"
      VM_SIZE_USED="$size"
      return 0
    fi
    # Cualquier otro error se muestra completo y detiene el despliegue
    grep -qE "$CAPACITY_ERRORS" "$errors" || break
    warn "$region no tiene capacidad ahora para $size."
    # Un fallo de asignación puede dejar la VM creada en estado Failed
    if exists az vm show -g "$RG" -n "$vm"; then
      az vm delete -g "$RG" -n "$vm" --yes -o none || break
    fi
    remaining=()
    for candidate in "${candidates[@]}"; do
      [[ "$candidate" == "$size" ]] || remaining+=("$candidate")
    done
    candidates=("${remaining[@]}")
    ((${#candidates[@]} > 0)) || break
    size="$(pick_vm_size "$region" 1 "${candidates[@]}")" || break
  done
  cat "$errors" >&2
  rm -f "$errors"
  return 1
}

# run_in_vm <vm> <script>: ejecuta un script en la VM (Run Command) y devuelve su salida
run_in_vm() {
  az vm run-command invoke -g "$RG" -n "$1" --command-id RunShellScript \
    --scripts "$2" --query "value[0].message" -o tsv
}
