# UniFi WAN port-forwards for the cluster's public front door.
#
# The UniFi provider's unifi_port_forward changed schema with no state upgrade,
# so both rules are dropped from state here, left in place on the controller, and
# imported under the new schema with the provider upgrade.
removed {
  from = unifi_port_forward.shared_ingress_https
  lifecycle {
    destroy = false
  }
}

removed {
  from = unifi_port_forward.homeassistant_tls
  lifecycle {
    destroy = false
  }
}
