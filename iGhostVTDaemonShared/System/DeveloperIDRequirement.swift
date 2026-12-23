#if os(macOS)
    /// The code-signing requirement for anything signed with `team`'s Developer ID.
    func developerIDRequirement(team: String) -> String {
        "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists "
            + "and certificate leaf[subject.OU] = \"\(team)\""
    }
#endif
