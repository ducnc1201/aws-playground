# Exercise 3a and 3b: rename, switch to for_each, move into a module. Without these blocks Terraform would
# destroy every network resource and create new ones (new ids, an outage for anything inside the VPC).
# Keep moved blocks until every state that used the old addresses has been applied, then they can go.

moved {
  from = aws_vpc.this
  to   = module.network.aws_vpc.main
}

moved {
  from = aws_subnet.a
  to   = module.network.aws_subnet.public["a"]
}

moved {
  from = aws_subnet.b
  to   = module.network.aws_subnet.public["b"]
}

moved {
  from = aws_internet_gateway.this
  to   = module.network.aws_internet_gateway.main
}

moved {
  from = aws_route_table.public
  to   = module.network.aws_route_table.public
}

moved {
  from = aws_route_table_association.a
  to   = module.network.aws_route_table_association.public["a"]
}

moved {
  from = aws_route_table_association.b
  to   = module.network.aws_route_table_association.public["b"]
}
