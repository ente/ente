package ente

const PhotobookTokenPrefix = "photobook_"

type PhotobookImport struct {
	CollectionID       int64  `json:"collectionID" binding:"required"`
	EncryptedKey       string `json:"encryptedKey" binding:"len=64,base64"`
	KeyDecryptionNonce string `json:"keyDecryptionNonce" binding:"len=32,base64"`
}

type PhotobookAccess struct {
	AccessToken        string `json:"accessToken"`
	ExpiresAt          int64  `json:"expiresAt"`
	EncryptedKey       string `json:"encryptedKey"`
	KeyDecryptionNonce string `json:"keyDecryptionNonce"`
}
