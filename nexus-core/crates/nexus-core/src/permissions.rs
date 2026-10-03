use crate::error::NexusError;

/// A permission the platform must obtain. Core never shows a dialog.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PermissionRequirement {
    pub feature: String,
    pub permission: String,
}

pub fn gate(granted: bool, feature: &str, permission: &str) -> Result<(), NexusError> {
    if granted {
        Ok(())
    } else {
        Err(NexusError::PermissionRequired {
            feature: feature.to_string(),
            permission: permission.to_string(),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_permission_is_not_success() {
        let err = gate(false, "file-transfer", "filesystem.read").unwrap_err();
        assert_eq!(
            err,
            NexusError::PermissionRequired {
                feature: "file-transfer".into(),
                permission: "filesystem.read".into(),
            }
        );
    }
}
