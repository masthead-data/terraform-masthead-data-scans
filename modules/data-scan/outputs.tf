output "name" { value = module.sql.name }
output "target" { value = module.sql.target }
output "frequency" { value = module.sql.frequency }
output "warnings" { value = module.sql.warnings }
output "scan_id" { value = try(masthead_data_scan.this[0].id, null) }
output "masthead_enabled" { value = module.sql.masthead_enabled }
