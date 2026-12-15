// The Appalachian name tables (docs/design/story-engine.md 2.10, chunk 3.4). Invented and common hill-country words: no real or
// famous person is named. Naming.swift joins them as "Given Surname", "Prefix Suffix" and "Given's Noun"; every combination
// is 2 to 24 characters of letters, spaces, dots, apostrophes and hyphens (the entity name rule), which a test checks.

enum AppalachianNames {
    static let tables = NameTables(given: given, surnames: surnames, placePrefixes: placePrefixes, placeSuffixes: placeSuffixes, thingNouns: thingNouns)

    static let given = [
        "Abner", "Ada", "Alma", "Amos", "Arlo", "Beulah", "Birdie", "Boone", "Cal", "Clem",
        "Cora", "Cyrus", "Dessie", "Dewey", "Dolly", "Eli", "Elmer", "Eula", "Ezra", "Fern",
        "Flora", "Gideon", "Hank", "Hattie", "Hollis", "Homer", "Ida", "Ira", "Jasper", "Jed",
        "Josiah", "June", "Kit", "Lemuel", "Lettie", "Lula", "Mabel", "Mattie", "Mose", "Nell",
        "Noble", "Odell", "Opal", "Orrin", "Otis", "Pearl", "Rafe", "Roscoe", "Ruby", "Sadie",
        "Silas", "Tansy", "Thad", "Una", "Vesta", "Virgil", "Wade", "Willa", "Winnie", "Zeb",
    ]

    static let surnames = [
        "Absher", "Adkins", "Bailey", "Banks", "Blevins", "Boggs", "Bowman", "Burress", "Cantrell", "Caudill",
        "Combs", "Cox", "Crabtree", "Dillard", "Dotson", "Dunn", "Ellis", "Estep", "Farley", "Fields",
        "Fugate", "Gentry", "Gibson", "Greer", "Hager", "Harmon", "Hensley", "Holbrook", "Hubbard", "Isaacs",
        "Jarrell", "Kessler", "Lambert", "Lester", "Mabry", "Maynard", "Moody", "Napier", "Osborne", "Pennington",
        "Pruitt", "Queen", "Ramey", "Roark", "Salyer", "Shepherd", "Sizemore", "Skeens", "Stidham", "Tackett",
        "Triplett", "Vance", "Varney", "Wagner", "Whitt", "Wilder", "Yates", "Yost", "Slone", "Tolliver",
    ]

    static let placePrefixes = [
        "Acorn", "Alder", "Apple", "Ash", "Badger", "Bear", "Beaver", "Beech", "Birch", "Bitter",
        "Black", "Blue", "Bramble", "Briar", "Buck", "Buzzard", "Cabin", "Cedar", "Cherry", "Chestnut",
        "Clay", "Cold", "Coon", "Copper", "Cove", "Crow", "Dogwood", "Dry", "Eagle", "Elder",
        "Elk", "Fern", "Fiddle", "Fox", "Gander", "Ginseng", "Goose", "Granny", "Gray", "Green",
        "Hawk", "Hazel", "Hemlock", "Hickory", "Honey", "Hog", "Holly", "Iron", "Ivy", "Jay",
        "Juniper", "Lick", "Laurel", "Lonesome", "Lost", "Maple", "Meadow", "Mill", "Moss", "Mulberry",
        "Muddy", "Oak", "Otter", "Owl", "Panther", "Pawpaw", "Peach", "Persimmon", "Pine", "Pinch",
        "Plum", "Possum", "Poplar", "Quail", "Rabbit", "Raccoon", "Red", "Redbud", "Rock", "Rough",
        "Rowan", "Sage", "Sassafras", "Sawmill", "Shady", "Silver", "Slate", "Sourwood", "Spring", "Squirrel",
        "Stone", "Sugar", "Sumac", "Sycamore", "Thistle", "Turkey", "Walnut", "Whip", "White", "Willow",
    ]

    static let placeSuffixes = [
        "Hollow", "Gap", "Fork", "Branch", "Ridge", "Knob", "Run", "Creek", "Bottom", "Spring",
        "Cove", "Bend", "Mill", "Flat", "Ford", "Hill",
    ]

    static let thingNouns = [
        "Fiddle", "Mule", "Wagon", "Banjo", "Still", "Churn", "Rocker", "Lantern", "Hound", "Truck",
        "Plow", "Kettle", "Quilt", "Skiff", "Cart", "Ladle", "Barrel", "Anvil", "Mandolin", "Jar",
        "Spade", "Porch", "Hat", "Cane", "Stove", "Horse", "Goat", "Bell", "Loom", "Basket",
        "Pickup", "Shovel", "Axe", "Crock", "Bench", "Pie Tin", "Dulcimer", "Jug", "Mailbox", "Buggy",
    ]
}
