package main

import (
	"encoding/base64"
	"net/url"
	"reflect"
	"strings"
	"testing"
)

const xrayExample = "vless://a3e1e0f1-2c9b-4fef-abe6-ed637842d853@vpn.example.net:443"

func TestSubscriptionExpiry(t *testing.T) {
	for header, want := range map[string]int64{
		"upload=40; download=50; total=999; expire=1800000000": 1800000000,
		"Expire = 1800000000":    1800000000,
		"":                       0,
		"expire=0":               0,
		"expire=-1":              0,
		"expire=soon":            0,
		"expire=999999999999999": 0,
	} {
		if got := subscriptionExpiry(header); got != want {
			t.Errorf("subscriptionExpiry(%q) = %d, want %d", header, got, want)
		}
	}
}

func TestSubscriptionNamesKeepUnicodeWithoutChangingOutbound(t *testing.T) {
	const name = "🇫🇮 Финляндия 👨‍💻 · Finland"
	link := []byte(xrayExample + "#" + url.PathEscape(name))
	names := map[string]string{}
	config, err := compileXrayWithNames(link, "full", testSecret, names)
	plain, plainErr := compileXray([]byte(xrayExample), "full", testSecret)
	if err != nil || plainErr != nil || names["rw-vless-1"] != name || !reflect.DeepEqual(config, plain) {
		t.Fatalf("Xray name was lost or changed the configuration: %v / %v", err, plainErr)
	}
	singBox, err := compile(link, "full", testSecret)
	singBoxPlain, plainErr := compile([]byte(xrayExample), "full", testSecret)
	if err != nil || plainErr != nil || singBox.Names["rw-node-1"] != name || !reflect.DeepEqual(singBox.Config, singBoxPlain.Config) {
		t.Fatalf("sing-box name was lost or changed the configuration: %v / %v", err, plainErr)
	}
	data := []byte(`{"remarks":"🇫🇮 Финляндия 👨‍💻 · Finland","outbounds":[{"protocol":"vless","tag":"proxy","settings":{"vnext":[{"address":"vpn.example.net","port":443,"users":[{"id":"a3e1e0f1-2c9b-4fef-abe6-ed637842d853"}]}]}},{"protocol":"freedom","tag":"direct"}]}`)
	names = map[string]string{}
	if _, err = compileXrayWithNames(data, "full", testSecret, names); err != nil || names["rw-vless-1"] != name {
		t.Fatalf("Xray JSON profile remarks were lost: %v", err)
	}
}

func TestXrayXHTTPLinkKeepsTransportAndReality(t *testing.T) {
	fields := url.Values{
		"type": {"xhttp"}, "security": {"reality"}, "host": {"front.example.net"},
		"sni": {"tls.example.net"}, "pbk": {base64.RawURLEncoding.EncodeToString(make([]byte, 32))},
		"sid": {"a101"}, "path": {"/transfer?q=1"}, "mode": {"stream-up"},
		"extra": {`{"scMaxEachPostBytes":900000}`},
	}
	config, err := compileXray([]byte(xrayExample+"?"+fields.Encode()), "routewolf", strings.Repeat("b", 48))
	if err != nil {
		t.Fatal(err)
	}
	inbounds := config["inbounds"].([]object)
	if obj(inbounds[0]["settings"])["name"] != "rwsub0" || inbounds[1]["listen"] != "127.0.0.1" {
		t.Fatal("expected local TUN and loopback health probe")
	}
	stream := obj(config["outbounds"].([]object)[0]["streamSettings"])
	transport, reality := obj(stream["xhttpSettings"]), obj(stream["realitySettings"])
	if stream["network"] != "xhttp" || transport["mode"] != "stream-up" || transport["path"] != "/transfer?q=1" ||
		transport["host"] != "front.example.net" || integer(obj(transport["extra"])["scMaxEachPostBytes"]) != 900000 ||
		reality["shortId"] != "a101" || reality["serverName"] != "tls.example.net" {
		t.Fatal("XHTTP or REALITY parameters were lost")
	}
}

func TestXrayBase64SubscriptionKeepsMultipleVlessNodes(t *testing.T) {
	data := "# nodes\n" + xrayExample + "?type=grpc&serviceName=demo\n" +
		"trojan://example.net\n" + xrayExample + "?type=xhttp&mode=packet-up\n"
	config, err := compileXray([]byte(base64.RawStdEncoding.EncodeToString([]byte(data))), "full", strings.Repeat("a", 48))
	if err != nil || len(config["outbounds"].([]object)) != 2 || config["observatory"] == nil || config["routing"] == nil {
		t.Fatalf("expected two VLESS nodes and health-based selection: %v", err)
	}
}

func TestXrayJSONImportsOnlyUsableOutbounds(t *testing.T) {
	data := []byte(`[{
		"inbounds":[{"protocol":"http","listen":"0.0.0.0","port":8888}],
		"outbounds":[{"protocol":"vless","tag":"provider",
			"settings":{"vnext":[{"address":"vpn.example.net","port":443,
				"users":[{"id":"a3e1e0f1-2c9b-4fef-abe6-ed637842d853","encryption":"none"}]}]},
			"streamSettings":{"network":"xhttp","security":"tls","tlsSettings":{"serverName":"vpn.example.net"},
				"xhttpSettings":{"path":"/route","mode":"packet-up","scMaxEachPostBytes":900000}}}],
		"dns":{"servers":["203.0.113.2"]},"routing":{"rules":[]}
	}]`)
	for _, source := range [][]byte{data, []byte(base64.RawURLEncoding.EncodeToString(data))} {
		config, err := compileXray(source, "full", strings.Repeat("b", 48))
		if err != nil {
			t.Fatal(err)
		}
		nodes := config["outbounds"].([]object)
		stream := obj(nodes[0]["streamSettings"])
		settings := obj(stream["xhttpSettings"])
		if len(nodes) != 1 || nodes[0]["tag"] != "rw-vless-1" || stream["network"] != "xhttp" ||
			settings["path"] != "/route" || integer(obj(settings["extra"])["scMaxEachPostBytes"]) != 900000 ||
			config["dns"] != nil || config["routing"] != nil || len(config["inbounds"].([]object)) != 2 {
			t.Fatal("lost XHTTP settings or imported provider runtime directives")
		}
	}
}

func TestXrayRejectsUnusableOrUnsafeLinks(t *testing.T) {
	for _, invalid := range []string{
		xrayExample + "?type=quic",
		xrayExample + "?type=xhttp&mode=invalid",
		xrayExample + "?type=xhttp&extra=" + url.QueryEscape(`{"downloadSettings":{"address":"127.0.0.1"}}`),
		strings.Replace(xrayExample, "vpn.example.net", "127.0.0.1", 1),
	} {
		if _, err := compileXray([]byte(invalid), "full", strings.Repeat("a", 48)); err == nil {
			t.Fatal("unusable profile was accepted")
		}
	}
}

func TestHysteriaLinks(t *testing.T) {
	for _, scheme := range []string{"hy2", "hysteria2"} {
		link := scheme + "://user%3Atest@example.org:8443/?sni=example.net"
		n := xrayNode(link + "#Example")
		stream := obj(n["streamSettings"])
		if n["protocol"] != "hysteria" || obj(stream["hysteriaSettings"])["auth"] != "user:test" || obj(stream["tlsSettings"])["serverName"] != "example.net" || obj(n["settings"])["port"] != 8443 {
			t.Fatal("invalid Hysteria 2 output")
		}
		for _, suffix := range []string{"&insecure=1", "&obfs=salamander", "&pinSHA256=test"} {
			if xrayNode(link+suffix) != nil {
				t.Fatal("unsupported option ignored")
			}
		}
	}
}
