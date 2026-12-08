output "scans" {
  description = "Every scan with its target table and Masthead link."
  value = {
    for k, m in module.scan : k => {
      name      = m.name
      frequency = m.frequency
      table     = m.target
      masthead  = m.masthead_enabled ? coalesce(m.scan_id, "pending") : "disabled (masthead.enabled: false)"
    }
  }
}

output "warnings" {
  description = "Spec warnings: snapshot scans without history, specs without a series list, history Masthead does not read."
  value       = { for k, m in module.scan : k => m.warnings if length(m.warnings) > 0 }
}
