const regionNames = new Intl.DisplayNames(["en"], { type: "region" });

export const deliveryCountries =
    "AT AU BE CA CH CZ DE DK ES FI FR GB HK IE IL IT JP MY NL NO NZ PL PT SE SG US"
        .split(" ")
        .map((code) => ({ code, name: regionNames.of(code) ?? code }))
        .sort((a, b) => a.name.localeCompare(b.name, "en"));
