{{- $specName          := .Data.Provider.SpecName }}
{{- $uniqueFingerPrint := .Fingerprint }}

{{- range $_, $region := .Data.Regions }}

{{- $resourceSuffix := printf "%s_%s_%s" $region $specName $uniqueFingerPrint }}

provider "oci" {
  tenancy_ocid      = "{{ $.Data.Provider.GetOci.TenancyOCID }}"
  user_ocid         = "{{ $.Data.Provider.GetOci.UserOCID }}"
  fingerprint       = "{{ $.Data.Provider.GetOci.KeyFingerprint }}"
  private_key_path  = "{{ $specName }}"
  region            = "{{ $region }}"
  alias             = "networking_{{ $resourceSuffix }}"

  # Retry a failed API call for at most 2m (the default for 429 responses is 10m).
  retry_duration_seconds = 120
}

{{- end }}{{/* range .Data.Regions */}}
