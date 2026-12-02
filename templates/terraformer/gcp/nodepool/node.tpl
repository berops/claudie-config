{{- $clusterName           := .Data.ClusterData.ClusterName}}
{{- $clusterHash           := .Data.ClusterData.ClusterHash}}
{{- $uniqueFingerPrint     := .Fingerprint }}
{{- $isKubernetesCluster   := eq .Data.ClusterData.ClusterType "K8s" }}
{{- $isLoadbalancerCluster := eq .Data.ClusterData.ClusterType "LB" }}


{{- $nodepool       := .Data.NodePool }}
{{- $region         := $nodepool.Details.Region }}
{{- $specName       := $nodepool.Details.Provider.SpecName }}
{{- $resourceSuffix := printf "%s_%s_%s" $region $specName $uniqueFingerPrint }}
{{- $networking     := .Data.Networking.All }}
{{- $claudieSshPort := index $networking (printf "claudie_ssh_port_%s_%s" $specName $uniqueFingerPrint) }}

{{- if not $claudieSshPort }}{{ template "node.tpl: missing output 'claudie_ssh_port_<specName>_<fingerprint>' from the networking stage in .Networking.All" }}{{ end }}

# Fetch available zones for this region
data "google_compute_zones" "available_{{ $resourceSuffix }}" {
  provider = google.nodepool_{{ $resourceSuffix }}
  region   = "{{ $region }}"
  status   = "UP"
}

{{- if $isKubernetesCluster }}

variable "gcp_storage_disk_name_{{ $resourceSuffix }}" {
  default = "storage-disk"
  type    = string
}
{{- end }}{{/* if $isKubernetesCluster */}}

{{- range $_, $node := $nodepool.Nodes }}

{{- $computeExternalIpResourceName  := printf "%s_%s_external_ip" $node.Name $resourceSuffix }}
{{- $computeExternalIpName          := printf "i%s" $node.Name }}

resource "google_compute_address" "{{ $computeExternalIpResourceName }}" {
  provider      = google.nodepool_{{ $resourceSuffix }}
  name          = "{{ $computeExternalIpName }}"
  description   = "Managed by Claudie for cluster {{ $clusterName }}-{{ $clusterHash }}"

  timeouts {
    create = "12m"
    update = "12m"
    delete = "12m"
  }
}

{{- $computeInstanceResourceName  := printf "%s_%s" $node.Name $resourceSuffix }}
{{- $computeSubnetResourceName    := printf "%s_%s_subnet" $nodepool.Name $resourceSuffix }}
{{- $varStorageDiskName           := printf "gcp_storage_disk_name_%s" $resourceSuffix }}
{{- $isWorkerNodeWithDiskAttached := and (not $nodepool.IsControl) (gt $nodepool.Details.StorageDiskSize 0) }}

resource "google_compute_instance" "{{ $computeInstanceResourceName}}" {
  provider                  = google.nodepool_{{ $resourceSuffix }}
  {{- if $nodepool.Details.Zone }}
  zone                      = "{{ $nodepool.Details.Zone }}"
  {{- else }}
  zone                      = element(data.google_compute_zones.available_{{ $resourceSuffix }}.names, parseint(regex("[0-9a-f]+$", "{{ $node.Name }}"), 16))
  {{- end }}
  name                      = "{{ $node.Name }}"
  machine_type              = "{{ $nodepool.Details.ServerType }}"
  description               = "Managed by Claudie for cluster {{ $clusterName }}-{{ $clusterHash }}"
  allow_stopping_for_update = true

  {{- /* GPU + Spot scheduling: emit a single scheduling block. $hasGpu is
         built with nested ifs on purpose: Go template 'and' does not
         short-circuit, so 'and MachineSpec (gt ... 0)' would nil-deref
         when MachineSpec is unset. */}}
  {{- $hasGpu := false }}
  {{- if $nodepool.Details.MachineSpec }}
  {{-   if gt $nodepool.Details.MachineSpec.NvidiaGpuCount 0 }}
  {{-     $hasGpu = true }}
  {{-   end }}
  {{- end }}

  {{- if $hasGpu }}
  guest_accelerator {
    type  = "{{ $nodepool.Details.MachineSpec.NvidiaGpuType }}"
    count = {{ $nodepool.Details.MachineSpec.NvidiaGpuCount }}
  }
  {{- end }}{{/* if $hasGpu */}}

  {{- if or $hasGpu $nodepool.Details.Spot }}
  scheduling {
    {{- if $nodepool.Details.Spot }}
    provisioning_model          = "SPOT"
    preemptible                 = true
    automatic_restart           = false
    instance_termination_action = "DELETE"
    {{- end }}
    on_host_maintenance = "TERMINATE"
  }
  {{- end }}{{/* if or $hasGpu $nodepool.Details.Spot */}}

  network_interface {
    subnetwork = google_compute_subnetwork.{{ $computeSubnetResourceName }}.self_link
    access_config {
      nat_ip = google_compute_address.{{ $computeExternalIpResourceName }}.address
    }
  }

  metadata = {
    ssh-keys = "root:${file("./{{ $nodepool.Name }}")}"
  }

  labels = {
    managed-by = "claudie"
    claudie-cluster = "{{ $clusterName }}-{{ $clusterHash }}"
  }

  {{- if $isLoadbalancerCluster }}
  boot_disk {
    initialize_params {
      size = "50"
      image = "{{ $nodepool.Details.Image }}"
    }
  }
  metadata_startup_script = <<EOF
#!/bin/bash
set -euxo pipefail
# Allow ssh as root
echo 'PermitRootLogin without-password' >> /etc/ssh/sshd_config && echo 'PubkeyAuthentication yes' >> /etc/ssh/sshd_config
# Configure SSH port
echo "Port {{ $claudieSshPort }}" >> /etc/ssh/sshd_config
mkdir -p /etc/systemd/system/ssh.socket.d
cat <<SSHEOF > /etc/systemd/system/ssh.socket.d/override.conf
[Socket]
ListenStream=
ListenStream=0.0.0.0:{{ $claudieSshPort }}
SSHEOF
systemctl daemon-reload
systemctl restart ssh.socket

# The '|| true' part in the following cmd makes sure that this script doesn't fail when there is no sshd service.
sshd_active=$(systemctl is-active sshd 2>/dev/null || true)
ssh_active=$(systemctl is-active ssh 2>/dev/null || true)

if [ $sshd_active = 'active' ]; then
    systemctl restart sshd
fi

if [ $ssh_active = 'active' ]; then
    systemctl restart ssh
fi
EOF
  {{- end }}{{/* if $isLoadbalancerCluster */}}

  {{- if $isKubernetesCluster }}
  boot_disk {
    initialize_params {
      size = "100"
      image = "{{ $nodepool.Details.Image }}"
    }
  }

  metadata_startup_script = <<EOF
#!/bin/bash
set -euxo pipefail
# Allow ssh as root
echo 'PermitRootLogin without-password' >> /etc/ssh/sshd_config && echo 'PubkeyAuthentication yes' >> /etc/ssh/sshd_config
# Configure SSH port
echo "Port {{ $claudieSshPort }}" >> /etc/ssh/sshd_config
mkdir -p /etc/systemd/system/ssh.socket.d
cat <<SSHEOF > /etc/systemd/system/ssh.socket.d/override.conf
[Socket]
ListenStream=
ListenStream=0.0.0.0:{{ $claudieSshPort }}
SSHEOF
systemctl daemon-reload
systemctl restart ssh.socket

# The '|| true' part in the following cmd makes sure that this script doesn't fail when there is no sshd service.
sshd_active=$(systemctl is-active sshd 2>/dev/null || true)
ssh_active=$(systemctl is-active ssh 2>/dev/null || true)

if [ $sshd_active = 'active' ]; then
    systemctl restart sshd
fi

if [ $ssh_active = 'active' ]; then
    systemctl restart ssh
fi

# Create longhorn volume directory
mkdir -p /opt/claudie/data

{{- /* Only Mount disk for Worker nodes that have a non-zero requested disk size */}}
{{- if $isWorkerNodeWithDiskAttached }}

# Mount managed disk only when not mounted yet
sleep 50
disk=$(ls -l /dev/disk/by-id | grep "google-${var.{{ $varStorageDiskName }}}" | awk '{print $NF}')
disk=$(basename "$disk")
if ! grep -qs "/dev/$disk" /proc/mounts; then
  if ! blkid /dev/$disk | grep -q "TYPE=\"xfs\""; then
    mkfs.xfs /dev/$disk
  fi
  mount /dev/$disk /opt/claudie/data
  echo "/dev/$disk /opt/claudie/data xfs defaults 0 0" >> /etc/fstab
fi

{{- end }}{{/* if $isWorkerNodeWithDiskAttached */}}
EOF

  {{-   if $isWorkerNodeWithDiskAttached }}
  # As the storage disk is attached via google_compute_attached_disk,
  # we must ignore attached_disk property.
  lifecycle {
    ignore_changes = [attached_disk]
  }
  {{-   end }}{{/* if $isWorkerNodeWithDiskAttached */}}
  {{- end }}{{/* if $isKubernetesCluster */}}

  timeouts {
    create = "12m"
    update = "12m"
    delete = "12m"
  }
}

{{- if $isKubernetesCluster }}
{{-   if $isWorkerNodeWithDiskAttached }}

{{- $computeDiskResourceName          := printf "%s_%s_disk" $node.Name $resourceSuffix }}
{{- $computeDiskName                  := printf "%sd" $node.Name }}
{{- $computeAttachedDiskResourceName  := printf "%s_%s_disk_att" $node.Name $resourceSuffix }}

resource "google_compute_disk" "{{ $computeDiskResourceName }}" {
  provider = google.nodepool_{{ $resourceSuffix }}
  # suffix 'd' as otherwise the creation of the VM instance and attachment of the disk will fail, if having the same name as the node.
  name     = "{{ $computeDiskName }}"
  type     = "pd-ssd"
  {{- if $nodepool.Details.Zone }}
  zone     = "{{ $nodepool.Details.Zone }}"
  {{- else }}
  zone     = element(data.google_compute_zones.available_{{ $resourceSuffix }}.names, parseint(regex("[0-9a-f]+$", "{{ $node.Name }}"), 16))
  {{- end }}
  size     = {{ $nodepool.Details.StorageDiskSize }}

  labels = {
    managed-by = "claudie"
    claudie-cluster = "{{ $clusterName }}-{{ $clusterHash }}"
  }

  timeouts {
    create = "12m"
    update = "12m"
    delete = "12m"
  }
}

resource "google_compute_attached_disk" "{{ $computeAttachedDiskResourceName }}" {
  provider    = google.nodepool_{{ $resourceSuffix }}
  disk        = google_compute_disk.{{ $computeDiskResourceName }}.id
  instance    = google_compute_instance.{{ $computeInstanceResourceName }}.id
  {{- if $nodepool.Details.Zone }}
  zone        = "{{ $nodepool.Details.Zone }}"
  {{- else }}
  zone        = element(data.google_compute_zones.available_{{ $resourceSuffix }}.names, parseint(regex("[0-9a-f]+$", "{{ $node.Name }}"), 16))
  {{- end }}
  device_name = var.{{ $varStorageDiskName }}
}

{{-   end }}{{/* if $isWorkerNodeWithDiskAttached */}}
{{- end }}{{/* if $isKubernetesCluster */}}

{{- end }}{{/* range $nodepool.Nodes */}}

output "{{ $nodepool.Name }}_{{ $specName }}_{{ $uniqueFingerPrint }}" {
  value = {
    {{- range $node := $nodepool.Nodes }}
    {{- $computeInstanceResourceName  := printf "%s_%s" $node.Name $resourceSuffix }}
    "${google_compute_instance.{{ $computeInstanceResourceName }}.name}" = [google_compute_instance.{{ $computeInstanceResourceName }}.network_interface.0.access_config.0.nat_ip, "{{ $claudieSshPort }}"]
    {{- end }}
  }
}
