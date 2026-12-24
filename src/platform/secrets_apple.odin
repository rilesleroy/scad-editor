#+build darwin
package platform

import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import Sec "core:sys/darwin/Security"

SECRET_SERVICE :: "app.zcad.editor"
SEC_SUCCESS :: 0
SEC_NOT_FOUND :: -25300

cf_string :: proc(text: string) -> CF.StringRef {
	return CF.StringCreateWithBytes(nil, raw_data(text), CF.Index(len(text)), CF.StringEncoding(0x08000100), false)
}

cf_dictionary :: proc(keys, values: []rawptr) -> CF.DictionaryRef {
	return CF.DictionaryCreate(
		nil,
		raw_data(keys),
		raw_data(values),
		CF.Index(len(keys)),
		&CF.kTypeDictionaryKeyCallBacks,
		&CF.kTypeDictionaryValueCallBacks,
	)
}

secret_load :: proc(name: string) -> string {
	service, account := cf_string(SECRET_SERVICE), cf_string(name)
	defer CF.Release(service)
	defer CF.Release(account)
	query := cf_dictionary(
		{rawptr(Sec.kSecClass), rawptr(Sec.kSecAttrService), rawptr(Sec.kSecAttrAccount), rawptr(Sec.kSecReturnData)},
		{rawptr(Sec.kSecClassGenericPassword), rawptr(service), rawptr(account), rawptr(CF.kBooleanTrue)},
	)
	defer CF.Release(query)
	found: CF.TypeRef
	if Sec.SecItemCopyMatching(query, &found) != SEC_SUCCESS || found == nil {
		return ""
	}
	defer CF.Release(found)
	data := CF.DataRef(found)
	return strings.clone(string(([^]u8)(CF.DataGetBytePtr(data))[:CF.DataGetLength(data)]))
}

secret_store :: proc(name, value: string) -> bool {
	service, account := cf_string(SECRET_SERVICE), cf_string(name)
	defer CF.Release(service)
	defer CF.Release(account)
	query := cf_dictionary(
		{rawptr(Sec.kSecClass), rawptr(Sec.kSecAttrService), rawptr(Sec.kSecAttrAccount)},
		{rawptr(Sec.kSecClassGenericPassword), rawptr(service), rawptr(account)},
	)
	defer CF.Release(query)
	if value == "" {
		status := Sec.SecItemDelete(query)
		return status == SEC_SUCCESS || status == SEC_NOT_FOUND
	}
	data := CF.DataCreate(nil, raw_data(value), CF.Index(len(value)))
	defer CF.Release(data)
	change := cf_dictionary(
		{rawptr(Sec.kSecValueData), rawptr(Sec.kSecAttrAccessible)},
		{rawptr(data), rawptr(Sec.kSecAttrAccessibleWhenUnlockedThisDeviceOnly)},
	)
	defer CF.Release(change)
	status := Sec.SecItemUpdate(query, change)
	if status != SEC_NOT_FOUND {
		return status == SEC_SUCCESS
	}
	entry := cf_dictionary(
		{
			rawptr(Sec.kSecClass),
			rawptr(Sec.kSecAttrService),
			rawptr(Sec.kSecAttrAccount),
			rawptr(Sec.kSecValueData),
			rawptr(Sec.kSecAttrAccessible),
		},
		{
			rawptr(Sec.kSecClassGenericPassword),
			rawptr(service),
			rawptr(account),
			rawptr(data),
			rawptr(Sec.kSecAttrAccessibleWhenUnlockedThisDeviceOnly),
		},
	)
	defer CF.Release(entry)
	return Sec.SecItemAdd(entry, nil) == SEC_SUCCESS
}
