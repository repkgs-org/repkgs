package main

import (
	"cmp"
	"fmt"
	"io"
	"net/http"
	"os"
	"sync"
	"time"

	// the roots of Mozilla, for a sandbox without those of the system
	_ "golang.org/x/crypto/x509roots/fallback"
)

// client: ten minutes for one file, so that a mirror gets its turn when a host hangs
var client = sync.OnceValue(func() *http.Client {
	// Go does not know all_proxy
	if all := cmp.Or(os.Getenv("all_proxy"), os.Getenv("ALL_PROXY")); all != "" {
		for _, n := range [][2]string{{"http_proxy", "HTTP_PROXY"}, {"https_proxy", "HTTPS_PROXY"}} {
			if os.Getenv(n[0]) == "" && os.Getenv(n[1]) == "" {
				os.Setenv(n[0], all)
			}
		}
	}
	tr := http.DefaultTransport.(*http.Transport).Clone()
	// the file as the server has it, also when it calls a .tar.gz a compressed .tar
	tr.DisableCompression = true
	return &http.Client{Transport: tr, Timeout: 10 * time.Minute}
})

// download writes what url answers to the file. After an error there is no file
func download(url, to string) (err error) {
	req, err := http.NewRequest("GET", url, nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", "rig")
	resp, err := client().Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("%s: %s", url, resp.Status)
	}
	f, err := os.Create(to)
	if err != nil {
		return err
	}
	_, err = io.Copy(f, resp.Body)
	if err = cmp.Or(err, f.Close()); err != nil {
		os.Remove(to)
		return fmt.Errorf("%s: %w", url, err)
	}
	return nil
}
