variable "ids" {
  description = "IDs of the hand-made resources. clickops/create.sh writes them to work/ids.auto.tfvars.json."
  type        = map(string)
}
