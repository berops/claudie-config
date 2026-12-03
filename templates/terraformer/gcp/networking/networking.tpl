{{- $clusterName           := .Data.ClusterData.ClusterName}}
{{- $clusterHash           := .Data.ClusterData.ClusterHash}}
{{- $specName              := .Data.Provider.SpecName }}
{{- $uniqueFingerPrint     := .Fingerprint }}
{{- $isKubernetesCluster   := eq .Data.ClusterData.ClusterType "K8s" }}
{{- $isLoadbalancerCluster := eq .Data.ClusterData.ClusterType "LB" }}
{{- $LoadBalancerRoles     := .Data.LBData.Roles }}
{{- $K8sHasAPIServer       := .Data.K8sData.HasAPIServer }}

locals {
  claudie_ssh_port_{{ $specName }}_{{ $uniqueFingerPrint }} = 22522
}

{{- range $_, $region := .Data.Regions }}

{{- $resourceSuffix := printf "%s_%s_%s" $region $specName $uniqueFingerPrint }}

{{- /* GCP limits resource names to 63 characters. The network and firewall names are
       '<3-char prefix><clusterHash><fingerprint>-<region>', so the fingerprint is cut to
       whatever the region leaves. Regions short enough keep the full fingerprint, which
       keeps names identical to the previous scheme. The fingerprint tells networks of
       different template versions apart, so refuse to build if too little of it remains. */}}
{{- $minFingerPrintLen := 8 }}
{{- $fingerPrintLen    := int (sub 63 (add (len "net") (len $clusterHash) (len "-") (len $region))) }}
{{- if lt $fingerPrintLen $minFingerPrintLen }}{{ template "networking.tpl: region name too long, the network/firewall name would exceed GCP's 63 character limit" }}{{ end }}
{{- $shortFingerPrint  := trunc $fingerPrintLen $uniqueFingerPrint }}

{{- $computeNetworkResourceName  := printf "network_%s"   $resourceSuffix }}
{{- $computeNetworkName          := printf "net%s%s-%s"   $clusterHash $shortFingerPrint $region }}

resource "google_compute_network" "{{ $computeNetworkResourceName }}" {
  provider                = google.networking_{{ $resourceSuffix }}
  name                    = "{{ $computeNetworkName }}"
  auto_create_subnetworks = false
  description             = "Managed by Claudie for cluster {{ $clusterName }}-{{ $clusterHash }}"

  timeouts {
    create = "12m"
    update = "12m"
    delete = "12m"
  }
}

{{- $computeFirewallResourceName     := printf "firewall_%s"  $resourceSuffix }}
{{- $computeFirewallName             := printf "fwl%s%s-%s"   $clusterHash $shortFingerPrint $region }}

resource "google_compute_firewall" "{{ $computeFirewallResourceName }}" {
  provider     = google.networking_{{ $resourceSuffix }}
  name         = "{{ $computeFirewallName }}"
  network      = google_compute_network.{{ $computeNetworkResourceName }}.self_link
  description  = "Managed by Claudie for cluster {{ $clusterName }}-{{ $clusterHash }}"

  {{- if $isLoadbalancerCluster }}
  {{-   range $role := $LoadBalancerRoles }}
  allow {
    protocol = "{{ $role.Protocol }}"
    ports    = ["{{ $role.Port }}"]
  }
  {{-   end }}{{/* range $LoadBalancerRoles */}}
  {{- end }}{{/* if $isLoadbalancerCluster */}}

  {{- if $isKubernetesCluster }}
  {{-   if $K8sHasAPIServer }}
  allow {
    protocol = "TCP"
    ports    = ["6443"]
  }
  {{-   end }}{{/* if $K8sHasAPIServer */}}
  {{- end }}{{/* if $isKubernetesCluster */}}

  allow {
    protocol = "UDP"
    ports    = ["51820"]
  }

  allow {
    protocol = "TCP"
    ports    = [tostring(local.claudie_ssh_port_{{ $specName }}_{{ $uniqueFingerPrint }})]
  }

  allow {
    protocol = "icmp"
  }

  source_ranges = [
    "0.0.0.0/0",
  ]

  timeouts {
    create = "12m"
    update = "12m"
    delete = "12m"
  }
}

output "{{ $computeNetworkResourceName }}" {
  value = google_compute_network.{{ $computeNetworkResourceName }}.self_link
}

{{- end }}{{/* range .Data.Regions */}}

output "claudie_ssh_port_{{ $specName }}_{{ $uniqueFingerPrint }}" {
  value = tostring(local.claudie_ssh_port_{{ $specName }}_{{ $uniqueFingerPrint }})
}
