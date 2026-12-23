variable "region" {
  type    = string
  default = "us-east-1"
}

variable "allowed_account_id" {
  description = "Terraform refuses to run against any other account. This is the member account."
  type        = string
  default     = "575936991244"
}

variable "availability_zone" {
  description = "One AZ for everything: no cross-AZ traffic charges. Change it if Spot has no capacity here."
  type        = string
  default     = "us-east-1a"
}

variable "use_spot" {
  description = "Spot is much cheaper. AWS can take an instance back with 2 minutes notice; set false if that happens to you."
  type        = bool
  default     = true
}

variable "management_instance_type" {
  description = "Rancher server node. 8 GB is below the 16 GB the Rancher docs ask for, but enough for one small cluster. Not a T3a: Rancher uses CPU steadily, and burst credits would cost more than they save."
  type        = string
  default     = "m6a.large"
}

variable "server_instance_type" {
  description = "Downstream control plane and etcd node. RKE2 needs 4 GB and recommends 8 GB."
  type        = string
  default     = "t3a.large"
}

variable "worker_instance_type" {
  description = "Downstream worker node. 4 GB is the RKE2 minimum."
  type        = string
  default     = "t3a.medium"
}

variable "auto_terminate_minutes" {
  description = "Every instance shuts down and terminates itself this long after boot. The safety net if you forget to destroy."
  type        = number
  default     = 360
}

variable "ssh_public_key_path" {
  description = "Create it with: ssh-keygen -t ed25519 -N '' -f ~/.ssh/rancher-lab"
  type        = string
  default     = "~/.ssh/rancher-lab.pub"
}
