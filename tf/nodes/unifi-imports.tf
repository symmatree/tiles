# Adopt the UniFi objects that existed before provider 0.70, which renamed
# unifi_user to unifi_client and changed unifi_port_forward's schema with no way
# to carry state across. Clients import by MAC; port forwards by the controller's
# rule ID, which exists only on prod.

import {
  for_each = var.virtual_machines
  to       = module.cluster.module.talos-vm[each.key].unifi_client.vm_client
  id       = each.value.mac_address
}

import {
  for_each = var.metal_amd_nodes
  to       = module.cluster.module.talos-amd-metal[each.key].unifi_client.metal_client[0]
  id       = each.value.mac_address
}

import {
  for_each = var.metal_intel_nodes
  to       = module.cluster.module.talos-intel-metal[each.key].unifi_client.metal_client[0]
  id       = each.value.mac_address
}

import {
  for_each = var.ingress_lb_ip != "" ? toset(["6a4f7914c3a99dea8b6483d5"]) : toset([])
  to       = unifi_port_forward.shared_ingress_https[0]
  id       = each.value
}

import {
  for_each = var.homeassistant_tls_lb_ip != "" ? toset(["6ad79d4d0dedd769f2bb95b0"]) : toset([])
  to       = unifi_port_forward.homeassistant_tls[0]
  id       = each.value
}
