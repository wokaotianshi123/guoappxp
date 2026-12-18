package core

import "testing"

func TestNetdiskProviderRetired(t *testing.T) {
	for _, descriptor := range registeredDescriptors() {
		if descriptor.ID == "netdisk" {
			t.Fatal("netdisk source should not be registered")
		}
	}
}
