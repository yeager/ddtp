function convertTimestamp(timestamp) {
    const date = new Date(1000 * timestamp);
    return date.toLocaleString();
}

function findAndConvertTimestamps() {
    const timestampsContainersList = document.querySelectorAll(".format-timestamps");
    const timestampsContainersArray = [...timestampsContainersList];
    timestampsContainersArray.forEach((container) => container.innerHTML = container.innerHTML.replace(/\d{10}/g, convertTimestamp));
}

findAndConvertTimestamps();