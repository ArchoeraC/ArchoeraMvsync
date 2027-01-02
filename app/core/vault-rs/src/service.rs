// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! vault 服务（命令语义）：init-crypto / init-file / init-m1 / init-m2a / init-m2b /
//! serve / destroy / status（与 C# VaultService.cs 行为一致）。

use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use subtle::ConstantTimeEq;
use zeroize::{Zeroize, Zeroizing};

use crate::crypto::{self, KdfParams};
use crate::device;
use crate::errors::{Result, VaultError};
use crate::format::{
    self, build_slot_ad, detect_slots_mode, validate_kdf, Entry, Slot, SlotKind, SlotsMode,
    VaultFile, VaultMode, ALG_AES256GCM, KEY_SIZE,
};
use crate::lockout::VaultLockout;
use crate::memguard::LockedBuffer;
use crate::recovery;
use crate::safefile::DataDirLock;
use crate::share::{self, NullSecretStore, SecretStore};

pub const VAULT_FILE_NAME: &str = "credentials.vault";
pub const AUTH_UID: &str = "__auth__";

const DEVICE_INFO: &str = "archoera.slot.device";
const RECOVERY_INFO: &str = "archoera.slot.recovery";
const PWDEV_INFO: &str = "archoera.slot.pwdev";

pub struct VaultService {
    data_dir: String,
    store: Box<dyn SecretStore>,
    lockout: VaultLockout,
}

impl VaultService {
    /// 默认后端选择（与 C# SelectDefaultStore 一致）：已存在 'S' vault → NullSecretStore；
    /// 其余 → 工厂分发。
    pub fn new(data_dir: &str) -> Result<Self> {
        let store = Self::select_default_store(data_dir)?;
        Ok(Self {
            data_dir: data_dir.to_string(),
            store,
            lockout: VaultLockout::new(data_dir),
        })
    }

    /// 显式注入后端（等价 C# `new VaultService(dataDir, store)`）。
    pub fn with_store(data_dir: &str, store: Box<dyn SecretStore>) -> Self {
        Self {
            data_dir: data_dir.to_string(),
            store,
            lockout: VaultLockout::new(data_dir),
        }
    }

    fn select_default_store(data_dir: &str) -> Result<Box<dyn SecretStore>> {
        let path = Path::new(data_dir).join(VAULT_FILE_NAME);
        if path.exists() {
            if let Ok(h) = format::read_header(&path.to_string_lossy()) {
                if h.mode == VaultMode::Slots || h.mode == VaultMode::Plain {
                    return Ok(Box::new(NullSecretStore));
                }
            }
        }
        share::secret_store_factory(data_dir)
    }

    pub fn vault_path(&self) -> String {
        Path::new(&self.data_dir)
            .join(VAULT_FILE_NAME)
            .to_string_lossy()
            .into_owned()
    }

    pub fn initialized(&self) -> bool {
        Path::new(&self.vault_path()).exists()
    }

    pub fn backend(&self) -> &str {
        self.store.backend()
    }

    pub fn store(&self) -> &dyn SecretStore {
        &*self.store
    }

    pub fn lockout(&self) -> &VaultLockout {
        &self.lockout
    }

    pub fn mode(&self) -> Result<VaultMode> {
        if !self.initialized() {
            return Ok(VaultMode::Crypto);
        }
        Ok(format::read_header(&self.vault_path())?.mode)
    }

    pub fn slots_mode(&self) -> Result<SlotsMode> {
        if !self.initialized() {
            return Ok(SlotsMode::None);
        }
        let h = format::read_header(&self.vault_path())?;
        if h.mode == VaultMode::Slots {
            Ok(detect_slots_mode(&h.slot_kinds))
        } else {
            Ok(SlotsMode::None)
        }
    }

    pub fn current_kdf(&self) -> Result<Option<KdfParams>> {
        if !self.initialized() {
            return Ok(None);
        }
        Ok(format::read_header(&self.vault_path())?.kdf)
    }

    fn ensure_initialized(&self) -> Result<()> {
        if !self.initialized() {
            return Err(VaultError::invalid_operation("vault not initialized, initialize it first"));
        }
        Ok(())
    }

    // ── 初始化 ──────────────────────────────────────────────────────

    /// LEGACY crypto 单因子：K 整体入后端，vault 文件仅记后端指纹。
    pub fn init_crypto(&self, master: Option<Vec<u8>>) -> Result<()> {
        if self.initialized() {
            return Err(VaultError::invalid_operation(
                "vault already initialized, destroy it first",
            ));
        }
        // 跨进程写锁：初始化亦是「读-改-写」，与并发会话互斥（见 DataDirLock）。
        let _lock = DataDirLock::acquire(&self.data_dir)?;
        if let Some(m) = &master {
            if m.len() != KEY_SIZE {
                return Err(VaultError::argument(format!("master key must be {KEY_SIZE} bytes")));
            }
        }
        self.lockout.clear(self.store());
        // K（crypto 模式即主密钥）短时持有：Zeroizing 保证用后零化。
        let k = Zeroizing::new(match master {
            Some(mut m) => {
                let v = m.clone();
                m.zeroize();
                v
            }
            None => crypto::random_vec(KEY_SIZE)?,
        });
        let result = (|| -> Result<()> {
            self.lockout.set_share(self.store(), &k)?;
            let file = VaultFile {
                mode: VaultMode::Crypto,
                backend: Some(self.store.backend().to_string()),
                vault_id: None,
                created_at_ms: 0,
                alg: 0,
                slots: Vec::new(),
                entries: Vec::new(),
                trailer: None,
                mac_input: None,
            };
            format::save(&self.vault_path(), &file, None)
        })();
        if result.is_err() {
            let _ = std::fs::remove_file(self.vault_path());
        }
        result
    }

    /// 'P' 明文模式（显式降级）：无主密钥 / 无 OS 钥匙串 / 无 KDF，
    /// 条目以原文直接写入 vault 文件。仅由用户在设置页显式选择。
    pub fn init_plain(&self) -> Result<()> {
        if self.initialized() {
            return Err(VaultError::invalid_operation(
                "vault already initialized, destroy it first",
            ));
        }
        let _lock = DataDirLock::acquire(&self.data_dir)?;
        self.lockout.clear(self.store());
        let file = VaultFile {
            mode: VaultMode::Plain,
            backend: None,
            vault_id: None,
            created_at_ms: 0,
            alg: 0,
            slots: Vec::new(),
            entries: Vec::new(),
            trailer: None,
            mac_input: None,
        };
        let result = format::save(&self.vault_path(), &file, None);
        if result.is_err() {
            let _ = std::fs::remove_file(self.vault_path());
        }
        result
    }

    /// 'S' slots（F1 = 仅口令槽）。
    pub fn init_slots(&self, password: &[u8], kdf: Option<KdfParams>) -> Result<()> {
        if self.initialized() {
            return Err(VaultError::invalid_operation(
                "vault already initialized, destroy it first",
            ));
        }
        let _lock = DataDirLock::acquire(&self.data_dir)?;
        self.lockout.clear(self.store());
        let kdf = kdf.unwrap_or(KdfParams::DEFAULT);
        validate_kdf(kdf.m_kib, kdf.t, kdf.p)?;
        let vault_id = crypto::random_vec(format::VAULT_ID_SIZE)?;
        let created = now_ms();
        let master = Zeroizing::new(crypto::random_vec(KEY_SIZE)?);
        let salt = crypto::random_vec(format::SALT_SIZE)?;
        let ad = build_slot_ad(&vault_id, SlotKind::Password);
        let mut kek = LockedBuffer::take(crypto::argon2id(password, &salt, &ad, kdf, KEY_SIZE)?);
        let slot = kek.with_plain(|k| {
            format::wrap_slot(SlotKind::Password, Some(kdf), salt, k, &master, &ad)
        })?;
        let file = VaultFile {
            mode: VaultMode::Slots,
            backend: None,
            vault_id: Some(vault_id),
            created_at_ms: created,
            alg: ALG_AES256GCM,
            slots: vec![slot],
            entries: Vec::new(),
            trailer: None,
            mac_input: None,
        };
        let result = format::save(&self.vault_path(), &file, Some(&master));
        if result.is_err() {
            let _ = std::fs::remove_file(self.vault_path());
        }
        result
    }

    /// 'S' slots（F2 m2a = 口令+设备 + 恢复槽）；返回恢复码展示串。
    pub fn init_m2a(&self, password: &[u8], kdf: Option<KdfParams>) -> Result<String> {
        if self.initialized() {
            return Err(VaultError::invalid_operation(
                "vault already initialized, destroy it first",
            ));
        }
        let _lock = DataDirLock::acquire(&self.data_dir)?;
        self.lockout.clear(self.store());
        let kdf = kdf.unwrap_or(KdfParams::DEFAULT);
        validate_kdf(kdf.m_kib, kdf.t, kdf.p)?;
        let vault_id = crypto::random_vec(format::VAULT_ID_SIZE)?;
        let created = now_ms();
        let master = Zeroizing::new(crypto::random_vec(KEY_SIZE)?);
        let salt = crypto::random_vec(format::SALT_SIZE)?;
        let device_secret = Zeroizing::new(device::create_and_save(&self.data_dir)?);
        let recovery_bytes = Zeroizing::new(crypto::random_vec(recovery::BYTE_SIZE)?);
        let code = recovery::encode(&recovery_bytes);

        let build = || -> Result<VaultFile> {
            let pd_ad = build_slot_ad(&vault_id, SlotKind::PasswordDevice);
            let mut base_kek =
                LockedBuffer::take(crypto::argon2id(password, &salt, &pd_ad, kdf, KEY_SIZE)?);
            // HKDF 输入 `Argon2id(口令)‖deviceSecret` 直接拼进受保护缓冲，
            // 不产生无保护的中间 Vec（见 LockedBuffer::concat）。
            let mut ikm = base_kek.with_plain(|k| LockedBuffer::concat(&[k, &device_secret[..]]));
            let mut pd_kek = LockedBuffer::take(
                ikm.with_plain(|i| crypto::hkdf_sha256(i, &salt, PWDEV_INFO.as_bytes(), KEY_SIZE)),
            );
            let pd_slot = pd_kek.with_plain(|k| {
                format::wrap_slot(
                    SlotKind::PasswordDevice,
                    Some(kdf),
                    salt.clone(),
                    k,
                    &master,
                    &pd_ad,
                )
            })?;

            let rec_salt = crypto::random_vec(format::SALT_SIZE)?;
            let rec_ad = build_slot_ad(&vault_id, SlotKind::Recovery);
            let mut rec_kek = LockedBuffer::take(crypto::hkdf_sha256(
                &recovery_bytes,
                &rec_salt,
                RECOVERY_INFO.as_bytes(),
                KEY_SIZE,
            ));
            let rec_slot = rec_kek.with_plain(|k| {
                format::wrap_slot(SlotKind::Recovery, None, rec_salt, k, &master, &rec_ad)
            })?;

            Ok(VaultFile {
                mode: VaultMode::Slots,
                backend: None,
                vault_id: Some(vault_id.clone()),
                created_at_ms: created,
                alg: ALG_AES256GCM,
                slots: vec![pd_slot, rec_slot],
                entries: Vec::new(),
                trailer: None,
                mac_input: None,
            })
        };
        let file = match build() {
            Ok(f) => f,
            Err(e) => {
                let _ = std::fs::remove_file(self.vault_path());
                let _ = device::delete(&self.data_dir);
                return Err(e);
            }
        };
        let result = format::save(&self.vault_path(), &file, Some(&master));
        if result.is_err() {
            let _ = std::fs::remove_file(self.vault_path());
            let _ = device::delete(&self.data_dir);
        }
        result.map(|_| code)
    }

    /// 'S' slots（F2 m2b = 仅设备槽）。
    pub fn init_m2b(&self) -> Result<()> {
        if self.initialized() {
            return Err(VaultError::invalid_operation(
                "vault already initialized, destroy it first",
            ));
        }
        let _lock = DataDirLock::acquire(&self.data_dir)?;
        self.lockout.clear(self.store());
        let vault_id = crypto::random_vec(format::VAULT_ID_SIZE)?;
        let created = now_ms();
        let master = Zeroizing::new(crypto::random_vec(KEY_SIZE)?);
        let device_secret = Zeroizing::new(device::create_and_save(&self.data_dir)?);
        let salt = crypto::random_vec(format::SALT_SIZE)?;
        let ad = build_slot_ad(&vault_id, SlotKind::Device);
        let mut kek = LockedBuffer::take(crypto::hkdf_sha256(
            &device_secret,
            &salt,
            DEVICE_INFO.as_bytes(),
            KEY_SIZE,
        ));
        let build = || -> Result<VaultFile> {
            let slot = kek
                .with_plain(|k| format::wrap_slot(SlotKind::Device, None, salt, k, &master, &ad))?;
            Ok(VaultFile {
                mode: VaultMode::Slots,
                backend: None,
                vault_id: Some(vault_id.clone()),
                created_at_ms: created,
                alg: ALG_AES256GCM,
                slots: vec![slot],
                entries: Vec::new(),
                trailer: None,
                mac_input: None,
            })
        };
        let file = match build() {
            Ok(f) => f,
            Err(e) => {
                let _ = std::fs::remove_file(self.vault_path());
                let _ = device::delete(&self.data_dir);
                return Err(e);
            }
        };
        let result = format::save(&self.vault_path(), &file, Some(&master));
        if result.is_err() {
            let _ = std::fs::remove_file(self.vault_path());
            let _ = device::delete(&self.data_dir);
        }
        result
    }

    // ── 重键 KDF（不丢数据）────────────────────────────────────────

    pub fn change_kdf(&self, password: &[u8], kdf: KdfParams) -> Result<()> {
        self.ensure_initialized()?;
        validate_kdf(kdf.m_kib, kdf.t, kdf.p)?;
        // 跨进程写锁：重键同样是「读-改-写」（耗时可达秒级，正是丢失更新最易发生的窗口）。
        let _lock = DataDirLock::acquire(&self.data_dir)?;
        let mut vault = format::load(&self.vault_path())?;
        if vault.mode != VaultMode::Slots
            || vault.vault_id.is_none()
            || vault.mac_input.is_none()
            || vault.trailer.is_none()
        {
            return Err(VaultError::invalid_operation("this mode does not support changing the KDF"));
        }
        let kinds: Vec<SlotKind> = vault.slots.iter().map(|s| s.kind).collect();
        let slot_mode = detect_slots_mode(&kinds);
        let target = match slot_mode {
            SlotsMode::M1 => SlotKind::Password,
            SlotsMode::M2a => SlotKind::PasswordDevice,
            _ => return Err(VaultError::invalid_operation("this mode does not support changing the KDF")),
        };
        let index = vault
            .slots
            .iter()
            .position(|s| s.kind == target)
            .ok_or_else(|| VaultError::invalid_operation("vault has no password slot, cannot change the KDF"))?;
        let slot = vault.slots[index].clone();
        let vault_id = vault.vault_id.clone().unwrap();
        let ad = build_slot_ad(&vault_id, slot.kind);
        let new_salt = crypto::random_vec(format::SALT_SIZE)?;
        let new_nonce = crypto::random_vec(format::NONCE_SIZE)?;
        let device_secret = if slot.kind == SlotKind::PasswordDevice {
            Some(Zeroizing::new(device::load(&self.data_dir)?))
        } else {
            None
        };

        let mut old_base = LockedBuffer::take(crypto::argon2id(
            password, &slot.salt, &ad, slot.kdf, KEY_SIZE,
        )?);
        let mut old_kek = match &device_secret {
            Some(ds) => {
                let mut ikm = old_base.with_plain(|k| LockedBuffer::concat(&[k, &ds[..]]));
                LockedBuffer::take(ikm.with_plain(|i| {
                    crypto::hkdf_sha256(i, &slot.salt, PWDEV_INFO.as_bytes(), KEY_SIZE)
                }))
            }
            None => old_base,
        };
        let k =
            Zeroizing::new(old_kek.with_plain(|kek| {
                crypto::aes256gcm_decrypt(kek, &slot.nonce, &slot.wrapped, &ad)
            })?);

        let mac = format::compute_slots_mac(&k, vault.mac_input.as_ref().unwrap());
        if !bool::from(mac.ct_eq(vault.trailer.as_ref().unwrap().as_slice())) {
            return Err(VaultError::auth_tag(
                "slots vault trailing HMAC verify failed (header/entries tampered)",
            ));
        }

        let mut new_base =
            LockedBuffer::take(crypto::argon2id(password, &new_salt, &ad, kdf, KEY_SIZE)?);
        let mut new_kek = match &device_secret {
            Some(ds) => {
                let mut ikm = new_base.with_plain(|k| LockedBuffer::concat(&[k, &ds[..]]));
                LockedBuffer::take(ikm.with_plain(|i| {
                    crypto::hkdf_sha256(i, &new_salt, PWDEV_INFO.as_bytes(), KEY_SIZE)
                }))
            }
            None => new_base,
        };
        let wrapped =
            new_kek.with_plain(|kek| crypto::aes256gcm_encrypt(kek, &new_nonce, &k, &ad))?;
        vault.slots[index] = Slot {
            kind: slot.kind,
            kdf,
            salt: new_salt,
            nonce: new_nonce,
            wrapped,
        };
        format::save(&self.vault_path(), &vault, Some(&k))
    }

    // ── 解锁 ────────────────────────────────────────────────────────

    /// 重建主密钥到**受保护缓冲**（Unix mlock / Windows 按需加密；slots：secret/label 语义随因子模式；
    /// crypto：整体取回）。返回的 [LockedBuffer] 在 drop 时 zeroize + 解锁。
    pub fn load_master_key_into(
        &self,
        secret: Option<&[u8]>,
        label: Option<&str>,
    ) -> Result<LockedBuffer> {
        let vault = format::load(&self.vault_path())?;
        if vault.mode == VaultMode::Slots {
            let vault_id = vault.vault_id.clone().ok_or_else(|| {
                VaultError::invalid_data("incomplete slots vault header (missing vaultId/HMAC), refusing to load")
            })?;
            let mac_input = vault.mac_input.clone().ok_or_else(|| {
                VaultError::invalid_data("incomplete slots vault header (missing vaultId/HMAC), refusing to load")
            })?;
            let trailer = vault.trailer.clone().ok_or_else(|| {
                VaultError::invalid_data("incomplete slots vault header (missing vaultId/HMAC), refusing to load")
            })?;
            let kinds: Vec<SlotKind> = vault.slots.iter().map(|s| s.kind).collect();
            let slot_mode = detect_slots_mode(&kinds);
            let (slot, mut kek) = self.select_slot_and_kek(&vault, slot_mode, secret, label)?;
            let ad = build_slot_ad(&vault_id, slot.kind);
            let mut k =
                LockedBuffer::take(kek.with_plain(|kk| {
                    crypto::aes256gcm_decrypt(kk, &slot.nonce, &slot.wrapped, &ad)
                })?);
            let mac = k.with_plain(|kk| format::compute_slots_mac(kk, &mac_input));
            if !bool::from(mac.ct_eq(trailer.as_slice())) {
                return Err(VaultError::auth_tag(
                    "slots vault trailing HMAC verify failed (header/entries tampered)",
                ));
            }
            return Ok(k);
        }
        if vault.mode == VaultMode::Crypto {
            if let Some(b) = &vault.backend {
                if b != self.store.backend() {
                    return Err(VaultError::ShareBackendMismatch {
                        stored: b.clone(),
                        current: self.store.backend().to_string(),
                    });
                }
            }
            let k = self
                .lockout
                .get_share(self.store())?
                .ok_or_else(|| VaultError::ShareMissing(self.store.backend().to_string()))?;
            return Ok(LockedBuffer::take(k));
        }
        if vault.mode == VaultMode::Plain {
            // 明文模式没有主密钥；调用方只在 crypto 分支使用该 key，
            // 这里返回全零占位以满足统一会话签名。
            return Ok(LockedBuffer::take(vec![0u8; KEY_SIZE]));
        }
        Err(VaultError::invalid_data("unsupported vault mode, refusing to load"))
    }

    fn select_slot_and_kek(
        &self,
        vault: &VaultFile,
        slot_mode: SlotsMode,
        secret: Option<&[u8]>,
        label: Option<&str>,
    ) -> Result<(Slot, LockedBuffer)> {
        let vault_id = vault.vault_id.as_ref().unwrap();
        match slot_mode {
            SlotsMode::M1 => {
                if label.is_some() {
                    return Err(VaultError::invalid_operation("m1: slot label not accepted"));
                }
                let secret = secret.ok_or_else(|| {
                    VaultError::invalid_operation("slots mode: unlock requires a passphrase (4th handshake field)")
                })?;
                let slot = vault
                    .slots
                    .iter()
                    .find(|s| s.kind == SlotKind::Password)
                    .ok_or_else(|| VaultError::invalid_operation("vault has no password slot, cannot unlock"))?
                    .clone();
                let ad = build_slot_ad(vault_id, slot.kind);
                let kek = LockedBuffer::take(crypto::argon2id(
                    secret, &slot.salt, &ad, slot.kdf, KEY_SIZE,
                )?);
                Ok((slot, kek))
            }
            SlotsMode::M2a => {
                if label == Some("rec") {
                    let secret = secret.ok_or_else(|| {
                        VaultError::invalid_operation("m2a recovery path: recovery code required (4th handshake field)")
                    })?;
                    let slot = vault
                        .slots
                        .iter()
                        .find(|s| s.kind == SlotKind::Recovery)
                        .ok_or_else(|| {
                            VaultError::invalid_operation("vault has no recovery slot, cannot unlock with a recovery code")
                        })?
                        .clone();
                    let code_bytes = Zeroizing::new(recovery::decode_utf8(secret)?);
                    let kek = LockedBuffer::take(crypto::hkdf_sha256(
                        &code_bytes,
                        &slot.salt,
                        RECOVERY_INFO.as_bytes(),
                        KEY_SIZE,
                    ));
                    Ok((slot, kek))
                } else if let Some(l) = label {
                    Err(VaultError::invalid_operation(format!(
                        "m2a: unknown slot label [{l}]"
                    )))
                } else {
                    let secret = secret.ok_or_else(|| {
                        VaultError::invalid_operation("m2a: unlock requires a passphrase (4th handshake field)")
                    })?;
                    let pd_slot = vault
                        .slots
                        .iter()
                        .find(|s| s.kind == SlotKind::PasswordDevice)
                        .ok_or_else(|| {
                            VaultError::invalid_operation("vault has no password+device slot, cannot unlock")
                        })?
                        .clone();
                    let device_secret = Zeroizing::new(device::load(&self.data_dir)?);
                    let ad = build_slot_ad(vault_id, pd_slot.kind);
                    let mut base = LockedBuffer::take(crypto::argon2id(
                        secret,
                        &pd_slot.salt,
                        &ad,
                        pd_slot.kdf,
                        KEY_SIZE,
                    )?);
                    let mut ikm = base.with_plain(|k| LockedBuffer::concat(&[k, &device_secret[..]]));
                    let kek = LockedBuffer::take(ikm.with_plain(|i| {
                        crypto::hkdf_sha256(i, &pd_slot.salt, PWDEV_INFO.as_bytes(), KEY_SIZE)
                    }));
                    Ok((pd_slot, kek))
                }
            }
            SlotsMode::M2b => {
                if label.is_some() {
                    return Err(VaultError::invalid_operation(
                        "m2b: slot label not accepted (handshake has 3 fields only)",
                    ));
                }
                let slot = vault
                    .slots
                    .iter()
                    .find(|s| s.kind == SlotKind::Device)
                    .ok_or_else(|| VaultError::invalid_operation("vault has no device slot, cannot unlock"))?
                    .clone();
                let device_secret = Zeroizing::new(device::load(&self.data_dir)?);
                let kek = LockedBuffer::take(crypto::hkdf_sha256(
                    &device_secret,
                    &slot.salt,
                    DEVICE_INFO.as_bytes(),
                    KEY_SIZE,
                ));
                Ok((slot, kek))
            }
            SlotsMode::None => Err(VaultError::invalid_data(
                "unrecognized slots vault slot set (no usable factor), refusing to load",
            )),
        }
    }

    // ── 会话持钥路径 ────────────────────────────────────────────────

    pub fn get_or_create_auth_anchor(&self, master: &[u8]) -> Result<Vec<u8>> {
        // 跨进程写锁：首次会**写入**锚点条目（读-改-写）。
        let _lock = DataDirLock::acquire(&self.data_dir)?;
        let mut vault = format::load(&self.vault_path())?;
        if vault.mode == VaultMode::Plain {
            if let Some(entry) = vault.entries.iter().find(|e| e.uid == AUTH_UID) {
                return Ok(entry.ciphertext.clone());
            }
            let t = Zeroizing::new(crypto::random_vec(16)?);
            vault.entries.push(Entry {
                uid: AUTH_UID.to_string(),
                salt: Vec::new(),
                nonce: Vec::new(),
                ciphertext: t.to_vec(),
            });
            format::save(&self.vault_path(), &vault, None)?;
            return Ok(t.to_vec());
        }
        if let Some(entry) = vault.entries.iter().find(|e| e.uid == AUTH_UID) {
            return format::decrypt_entry(entry, master);
        }
        let t = Zeroizing::new(crypto::random_vec(16)?);
        let entry = format::encrypt_entry(AUTH_UID, &t, master)?;
        vault.entries.push(entry);
        format::save(&self.vault_path(), &vault, Some(master))?;
        Ok(t.to_vec())
    }

    pub fn get_with(&self, uid: &str, master: &[u8]) -> Result<Option<Vec<u8>>> {
        let vault = format::load(&self.vault_path())?;
        match vault.entries.iter().find(|e| e.uid == uid) {
            Some(e) if vault.mode == VaultMode::Plain => Ok(Some(e.ciphertext.clone())),
            Some(e) => Ok(Some(format::decrypt_entry(e, master)?)),
            None => Ok(None),
        }
    }

    pub fn set_with(&self, uid: &str, plaintext: &[u8], master: &[u8]) -> Result<()> {
        // 跨进程写锁：加载 → 改 → 保存 必须原子（否则并发会话静默丢更新）。
        let _lock = DataDirLock::acquire(&self.data_dir)?;
        let mut vault = format::load(&self.vault_path())?;
        vault.entries.retain(|e| e.uid != uid);
        if vault.mode == VaultMode::Plain {
            if plaintext.len() > format::MAX_PLAIN_ENTRY_BYTES {
                return Err(VaultError::argument(format!(
                    "credential too large: plaintext limit {} B, current {} B",
                    format::MAX_PLAIN_ENTRY_BYTES,
                    plaintext.len()
                )));
            }
            vault.entries.push(Entry {
                uid: uid.to_string(),
                salt: Vec::new(),
                nonce: Vec::new(),
                ciphertext: plaintext.to_vec(),
            });
            return format::save(&self.vault_path(), &vault, None);
        }
        let entry = format::encrypt_entry(uid, plaintext, master)?;
        vault.entries.push(entry);
        format::save(&self.vault_path(), &vault, Some(master))
    }

    pub fn delete_with(&self, uid: &str, master: &[u8]) -> Result<bool> {
        let _lock = DataDirLock::acquire(&self.data_dir)?;
        let mut vault = format::load(&self.vault_path())?;
        let before = vault.entries.len();
        vault.entries.retain(|e| e.uid != uid);
        let removed = vault.entries.len() < before;
        if removed {
            let key = if vault.mode == VaultMode::Plain {
                None
            } else {
                Some(master)
            };
            format::save(&self.vault_path(), &vault, key)?;
        }
        Ok(removed)
    }

    /// 全量销毁：份额 + vault 文件 + `.bak` + `device.key` + 锁定状态。
    pub fn destroy(&self) -> Result<()> {
        // 跨进程写锁：销毁与其它会话的写互斥（保留 `vault.lock` 本身，见 safefile::LOCK_NAME）。
        let _lock = DataDirLock::acquire(&self.data_dir)?;
        self.lockout.delete_share(self.store())?;
        let path = self.vault_path();
        let _ = std::fs::remove_file(&path);
        let _ = std::fs::remove_file(format!("{path}.bak"));
        // 遗留临时文件（`<vault>.tmp` 与带 pid 的 `<vault>.tmp.<pid>`）：一并清理，
        // 避免崩溃残留长期堆积（内容为密文，但没必要留）。
        if let Ok(entries) = std::fs::read_dir(&self.data_dir) {
            for e in entries.flatten() {
                let name = e.file_name();
                let name = name.to_string_lossy();
                if name.starts_with(&format!("{VAULT_FILE_NAME}.tmp")) {
                    let _ = std::fs::remove_file(e.path());
                }
            }
        }
        device::delete(&self.data_dir)?;
        self.lockout.clear(self.store());
        Ok(())
    }
}

pub fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}
