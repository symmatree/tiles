resource "proxmox_virtual_environment_vm" "main" {
  acpi          = true
  bios          = "seabios"
  description   = "${var.description} - ${var.vm_id} - ${var.name} - ${var.ip_address}"
  name          = var.name
  node_name     = var.node_name
  on_boot       = true
  pool_id       = null
  scsi_hardware = "virtio-scsi-single"
  tags          = []
  vm_id         = var.vm_id
  agent {
    enabled = true
    timeout = "15m"
    trim    = false
  }
  cpu {
    cores = var.num_cores
    type  = "x86-64-v3"
  }
  cdrom {
    file_id   = var.iso_id
    interface = "ide2"
  }
  disk {
    backup      = true
    cache       = "none"
    file_format = "raw"
    interface   = "scsi0"
    iothread    = true
    size        = var.disk_size_gb
    ssd         = false
  }
  memory {
    dedicated = var.ram_mb
    floating  = var.ram_mb
  }
  network_device {
    bridge      = "vmbr0"
    firewall    = true
    mac_address = var.mac_address
    # mtu=1 means use bridge MTU
    mtu    = 1
    queues = 16
  }
  operating_system {
    type = "l26"
  }
}

# The UniFi provider renamed unifi_user to unifi_client and cannot move state
# between them, so the reservation is dropped from state here, left in place on
# the controller, and adopted by unifi_client with the provider upgrade.
removed {
  from = unifi_user.vm_client
  lifecycle {
    destroy = false
  }
}

resource "talos_machine_configuration_apply" "this" {
  client_configuration        = var.client_configuration
  machine_configuration_input = var.machine_configuration
  node                        = var.ip_address
  config_patches              = var.config_patches

  depends_on = [proxmox_virtual_environment_vm.main]

  lifecycle {
    replace_triggered_by = [
      proxmox_virtual_environment_vm.main
    ]
  }
}
